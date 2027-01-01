import AppKit
import AVFoundation
import Carbon.HIToolbox
import ImageIO
import OSLog
import GrabCore
import SwiftUI
import UniformTypeIdentifiers

let log = Logger(subsystem: "io.github.striedinger.Grab", category: "app")

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var library: Library!
    private let hotkey = HotKey(id: 1), muteKey = HotKey(id: 2), cancelKey = HotKey(id: 3), doneKey = HotKey(id: 4)
    private var scroll: ScrollCapture?, pins: [Pin] = []
    private let overlay = SelectionOverlay(), strip = Strip()
    private var status: NSStatusItem!
    private var session: RecordingSession?, hud: RecordingHUD?, busy = false
    private var transcripts: [UUID: Task<[Word], Error>] = [:]
    private var editors: [UUID: EditorModel] = [:], pictures: [UUID: AnnotateModel] = [:]
    private var settings: SettingsModel?
    private var windows: [String: NSWindow] = [:]
    private var libraryModel: LibraryModel?
    private var phone: PhoneModel!

    func applicationDidFinishLaunching(_ n: Notification) {
        let fm = FileManager.default
        // GRAB_HOME keeps development runs away from the real library.
        let home = ProcessInfo.processInfo.environment["GRAB_HOME"].map { URL(fileURLWithPath: $0) }
        do {
            library = try Library(folder: home?.appendingPathComponent("files") ?? fm.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Grab"),
                                  support: home?.appendingPathComponent("support") ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Grab"))
        } catch { alert("Grab can't create its folder", error.localizedDescription); NSApp.terminate(nil); return }
        library.onChange = { [weak self] in self?.libraryModel?.version += 1 }
        library.onRename = { Clipboard.renamed($0, $1) }
        library.onTrash = { [weak self] id in self?.forget(id) }

        phone = PhoneModel(support: library.support, home: home)
        phone.receiver.onParcel = { [weak self] p, files in try self?.arrived(p, files) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon(recording: false)
        buildMenus()

        overlay.prepare()
        overlay.onChange = { [weak self] in self?.syncCamera() }
        overlay.onPick = { [weak self] t, mode in switch mode { case .shot: self?.shoot(t); case .scroll: self?.scrollShot(t); case .record: self?.record(t) } }
        overlay.onKeys = { [weak self] in self?.askForKeys() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.overlay.prepare() }

        hotkey.onPress = { [weak self] in self?.pressed() }
        muteKey.onPress = { [weak self] in self?.hud?.model.onMute() }
        #if DEBUG
        let testing = ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil || ProcessInfo.processInfo.environment["GRAB_SNAP"] != nil
        #else
        let testing = false
        #endif
        if !testing, !hotkey.register(code: Settings.keyCode, mods: Settings.keyMods) {
            alert("That shortcut is taken", "Another app is using \(HotKey.describe(code: Settings.keyCode, mods: Settings.keyMods)). Pick a different one in Settings.")
            showSettings()
        }
        // The first recognition after an install makes macOS prepare its models, which can
        // take a minute. Do that now, quietly, instead of during the first capture.
        DispatchQueue.global(qos: .utility).async {
            let t = CACurrentMediaTime()
            VideoSettings.warmUp()
            Recognizer.prepare()
            log.notice("models ready in \((CACurrentMediaTime() - t) * 1000, format: .fixed(precision: 0)) ms")
            #if DEBUG
            print("SNAP models ready in \(Int((CACurrentMediaTime() - t) * 1000)) ms"); fflush(stdout)
            #endif
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil { Task { @MainActor in await checkCapture() }; return }
        if let d = ProcessInfo.processInfo.environment["GRAB_SNAP"] { Task { @MainActor in await snapshotEverything(to: URL(fileURLWithPath: d)) }; return }
        #endif
        if !CGPreflightScreenCaptureAccess() || (!Settings.welcomed && library.items.isEmpty) { showWelcome() }
        Settings.welcomed = true
        Task { @MainActor in await catchUp() }
    }

    /// Work that would be lost by quitting: a capture that isn't in Captures yet, or edits not kept yet.
    private var saving = 0
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        if session == nil, saving == 0, library.stale.isEmpty, !pictures.values.contains(where: \.isChanged) { library.flush(); return .terminateNow }
        Task { @MainActor in
            if session != nil { Task { @MainActor in await finishRecording() } }
            for (id, m) in pictures { Task { @MainActor in await keepEdits(id, m) } }
            pictures = [:]
            func wait(_ s: Double, _ f: () -> Bool) async { let t = CACurrentMediaTime(); while f(), CACurrentMediaTime() - t < s { try? await Task.sleep(for: .milliseconds(50)) } }
            await wait(.infinity) { session != nil || saving > 0 }
            // Finished videos get a few seconds more. What isn't done by then is made at the next start.
            for id in library.stale where running[id] == nil { Task { @MainActor in try? await remake(id) } }
            await wait(8) { !library.stale.isEmpty }
            library.flush()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showLibrary(); return false }

    // MARK: Hotkey

    /// Opens the capture bar, closes it again, or stops a recording.
    private func pressed() {
        if session != nil { Task { @MainActor in await finishRecording() }; return }
        if scroll != nil { endScroll(true); return }
        if overlay.visible { overlay.hide(); return }
        guard !busy, allowed() else { return }
        let t0 = CACurrentMediaTime()
        overlay.show(.shot)
        CATransaction.flush()
        log.info("overlay shown in \((CACurrentMediaTime() - t0) * 1000, format: .fixed(precision: 1)) ms")
    }

    private func allowed() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        showWelcome()
        return false
    }
    private func showWelcome() {
        if let w = windows["welcome"] { NSApp.activate(); w.makeKeyAndOrderFront(nil); return }
        let m = WelcomeModel()
        m.start = { [weak self] in self?.windows["welcome"]?.close(); self?.menuShot() }
        m.reopen = { Self.reopen() }
        show("welcome", "", CGSize(width: 400, height: 470), WelcomeView(m: m), resizable: false)
    }
    /// macOS lets an app see the screen only from its next launch on.
    private static func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; open \"$1\"", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: Finished files

    /// Each new version of a finished file gets a number, and only the newest one is put in place.
    private var claims: [UUID: Int] = [:], running: [UUID: Task<Void, Error>] = [:], remaking: [UUID: Task<Void, Error>] = [:]
    @MainActor private func claim(_ id: UUID) -> Int { running[id]?.cancel(); claims[id, default: 0] += 1; return claims[id]! }
    /// Fails with a CancellationError when the capture was deleted or a newer version was asked for.
    @MainActor private func export(_ id: UUID, _ r: Recording, _ turn: Int, mark: Watermark? = Settings.mark, stamp: Stamp? = Settings.stamp(), picture: URL? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let c = library.item(id), claims[id] == turn else { if let picture { try? FileManager.default.removeItem(at: picture) }; throw CancellationError() }
        let master = library.masterURL(id), to = library.url(c)
        let t = Task {
            try await Exporter.export(master: master, recording: r, to: to, h264: Settings.h264, fps: Settings.fps, mark: mark, stamp: stamp, picture: picture, place: { [weak self] tmp in
                guard let self, claims[id] == turn else { throw CancellationError() }
                try library.put(tmp, for: id)
                // Only if nothing was changed since, such as in an open editor.
                if library.recording(id).map({ $0.looksLike(r) }) ?? true { library.markStale(id, false) }
                libraryModel?.version += 1
            }, progress: progress)
        }
        running[id] = t
        defer { if claims[id] == turn { running[id] = nil } }
        do { try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() } } catch {
            if claims[id] != turn { throw CancellationError() }
            throw error
        }
    }
    /// One check per recording, shared by saving it and an editor that is already open.
    private final class Check { var task: Task<[Privacy.Mask], Error>?, tell: [(Double) -> Void] = [] }
    private var checks: [UUID: Check] = [:]
    @MainActor private func masks(_ r: Recording, _ progress: @escaping (Double) -> Void) async throws -> [Privacy.Mask] {
        let id = r.id
        if let c = checks[id], let t = c.task { c.tell.append(progress); return try await t.value }
        let c = Check(), master = library.masterURL(id); c.tell = [progress]; checks[id] = c
        let t = Task { try await Privacy.scan(video: master, duration: r.duration, camera: r.camera ?? []) { p in DispatchQueue.main.async { c.tell.forEach { $0(p) } } } }
        c.task = t
        defer { checks[id] = nil }
        let m = try await t.value
        guard library.item(id) != nil else { throw CancellationError() }
        if var now = library.recording(id) { now.masks = m; try library.save(now) }
        editors[id]?.r.masks = m
        return m
    }
    /// Makes the finished file again from what is kept, for one that is out of date.
    @MainActor private func remake(_ id: UUID) async throws {
        if let t = remaking[id] { return try await t.value }
        let t = Task { @MainActor in
            defer { remaking[id] = nil }
            guard library.stale.contains(id), let c = library.item(id) else { return }
            if c.kind == .image { try await remakePicture(c); return }
            while library.stale.contains(id), var r = library.recording(id) {
                // Whoever is at it already may be making just this.
                if running[id] != nil { try await Task.sleep(for: .milliseconds(100)); continue }
                let turn = claim(id)
                if r.isPrivate, r.masks == nil { r.masks = try await masks(r) { _ in } }
                let master = library.masterURL(id), voice = VoiceCleaner.url(for: master)
                if r.hasCleanVoice, !FileManager.default.fileExists(atPath: voice.path) { try await VoiceCleaner.clean(master: master, duration: r.duration, to: voice) }
                do { try await export(id, r, turn) } catch is CancellationError { try Task.checkCancellation() }
            }
        }
        remaking[id] = t
        try await t.value
    }
    @MainActor private func remakePicture(_ c: Capture) async throws {
        guard let d = try? Data(contentsOf: library.editsURL(c.id)), let e = try? JSONDecoder().decode(ImageEdits.self, from: d) else { library.markStale(c.id, false); return }
        let from = library.originalURL(c.id), mark = e.watermark ? Settings.mark : nil, stamp = e.stamp ? Settings.stamp(at: c.created) : nil
        let out = try await Task.detached(priority: .userInitiated) {
            guard let i = Self.original(from, e) else { throw MovieError("The original picture couldn't be opened.") }
            guard let h = e.isPrivate ? Privacy.hide(try Privacy.scan(i), in: i) : i, let o = Annotation.render(h, e.marks, crop: e.crop, mark: mark, stamp: stamp) else { throw MovieError("Private info could not be blurred.") }
            return o
        }.value
        try await put(out, c.id)
    }
    /// Pictures from the iPhone are drawn on at the size it shows them, those from here at their own.
    private static func original(_ u: URL, _ e: ImageEdits) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        return e.isFullSize == true ? CGImageSourceCreateImageAtIndex(s, 0, nil) : Picture.load(s)
    }
    @MainActor private func put(_ i: CGImage, _ id: UUID) async throws {
        let png = try await Self.png(i), tmp = library.support.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try png.write(to: tmp)
        try library.put(tmp, for: id); library.markStale(id, false); libraryModel?.version += 1
    }
    /// After a crash, an empty battery or quitting in the middle of something.
    @MainActor private func catchUp() async {
        let back = await library.bringBack()
        if !back.isEmpty { log.notice("brought back \(back.count) recordings that were cut short") }
        for id in library.stale { do { try await remake(id) } catch { log.error("not made again: \(error.localizedDescription)") } }
    }
    /// Deleted: nothing may bring its files back.
    private func forget(_ id: UUID) {
        MainActor.assumeIsolated { _ = claim(id) }
        checks[id]?.task?.cancel(); transcripts[id]?.cancel()
        if strip.model?.id == id { strip.hide() }
        pictures[id]?.leaveAsIs = true
        for k in ["video", "image"] { windows["\(k)-\(id)"]?.close() }
    }
    private func trash(_ id: UUID) {
        if let why = library.trash(id) { alert(library.item(id) == nil ? "Not everything was deleted" : "Couldn't move it to the Trash", why) }
    }
    /// Runs once the finished file has the latest changes in it.
    private func whenReady(_ id: UUID, _ f: @escaping (URL) -> Void) {
        Task { @MainActor in
            do { try await remake(id); if let c = library.item(id) { f(library.url(c)) } }
            catch is CancellationError {} catch { alert("“\(title(id))” couldn't be finished", error.localizedDescription) }
        }
    }

    // MARK: Screenshots

    /// Captures are numbered as they start. A slow one that finishes late must not replace
    /// what a newer one put on the clipboard or on screen.
    private var started = 0, copied = 0
    private func next() -> Int { started += 1; return started }
    @discardableResult private func copy(_ n: Int, _ put: () -> Int) -> Int? {
        guard n >= copied else { return nil }
        copied = n; return put()
    }

    /// Only taking the picture blocks the next capture; blurring and saving happen behind it.
    private func shoot(_ t: Target) {
        var app: String?
        if case .window(_, _, let a) = t { app = a }
        take(app: app) { try await Capturer.image(t) }
    }

    /// The area stays as it is; you scroll, and what comes by is joined into one picture.
    private func scrollShot(_ t: Target) {
        busy = true
        let s = ScrollCapture(t)
        s.model.onDone = { [weak self] in self?.endScroll(true) }; s.model.onCancel = { [weak self] in self?.endScroll(false) }
        s.onFailure = { [weak self] _ in self?.endScroll(true) }   // keep what there is
        Task { @MainActor in
            strip.hide()
            do {
                try await s.start()
                scroll = s
                cancelKey.onPress = { [weak self] in self?.endScroll(false) }; doneKey.onPress = { [weak self] in self?.endScroll(true) }
                #if DEBUG
                if ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil { return }   // leaves your own keys alone
                #endif
                cancelKey.register(code: kVK_Escape, mods: 0); doneKey.register(code: kVK_Return, mods: 0)
            } catch { s.stop(); busy = false; alert("Couldn't start the capture", error.localizedDescription) }
        }
    }
    private func endScroll(_ keep: Bool) {
        guard let s = scroll else { return }
        scroll = nil; cancelKey.unregister(); doneKey.unregister()
        guard keep else { Task { @MainActor in s.stop() }; busy = false; return }
        var app: String?
        if case .window(_, _, let a) = s.target { app = a }
        take(app: app) { try await s.finish() }
    }

    #if DEBUG
    private static var seen: CGImage?
    private func grabbed(_ i: CGImage) { if ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil { Self.seen = i } }
    #else
    private func grabbed(_ i: CGImage) {}
    #endif

    private func pin(_ i: CGImage) {
        let mouse = NSEvent.mouseLocation
        let p = Pin(i, on: NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.screens[0], offset: CGFloat(pins.count % 8) * 24)
        p.onClose = { [weak self, weak p] in self?.pins.removeAll { $0 === p } }
        pins.append(p); p.orderFrontRegardless()
    }
    private func pin(file u: URL?) {
        guard let u, let src = CGImageSourceCreateWithURL(u as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else { alert("That file has moved", "It is no longer in the Grab folder."); return }
        pin(i)
    }

    private func take(app: String?, _ grab: @escaping @MainActor () async throws -> CGImage) {
        busy = true; saving += 1
        let t0 = CACurrentMediaTime(), n = next(), privacy = Settings.privacy, watermark = Settings.watermark, stamped = Settings.stamped
        Task { @MainActor in
            defer { saving -= 1 }
            let img: CGImage
            do { img = try await grab(); busy = false; grabbed(img) } catch { busy = false; alert("Couldn't take the screenshot", error.localizedDescription); return }
            log.info("picture taken in \((CACurrentMediaTime() - t0) * 1000, format: .fixed(precision: 0)) ms")
            let date = Date(), stamp = stamped ? Settings.stamp(at: date) : nil
            // Normally done before anyone would notice; only a slow one gets a card.
            var wait: StripModel?
            let slow = Task { @MainActor in
                try await Task.sleep(for: .milliseconds(500))
                guard n == started else { return }
                let w = StripModel(id: UUID(), isVideo: false, title: Recognizer.isReady ? "Blurring private info" : "Setting up blur, first time only")
                w.progress = 0.5; wait = w; strip.show(w)
            }
            defer { slow.cancel() }
            do {
                let (out, text) = try await Self.finish(img, privacy: privacy, watermark: watermark, stamp: stamp)
                let png = try await Self.png(out)
                copy(n) { Clipboard.copy(png: png) }
                log.info("on the clipboard in \((CACurrentMediaTime() - t0) * 1000, format: .fixed(precision: 0)) ms")
                try keep(out, png, n, original: img, privacy: privacy, watermark: watermark, stamp: stamp, date: date, text: text, app: app)
                // A newer capture was started meanwhile, so nothing took this card's place.
                if let w = wait, strip.model === w { strip.hide() }
            } catch { if let w = wait, strip.model === w { strip.hide() }; alert("Couldn't take the screenshot", error.localizedDescription) }
        }
    }

    /// Applies the modes that are on before anything reaches the clipboard or the disk.
    /// Also returns the text it read on the way, already redacted, so nothing is read twice.
    private static func finish(_ i: CGImage, privacy: Bool, watermark: Bool, stamp: Stamp?) async throws -> (CGImage, String?) {
        let mark = watermark ? Settings.mark : nil
        guard privacy || mark != nil || stamp != nil else { return (i, nil) }
        return try await Task.detached(priority: .userInitiated) {
            var out = i, text: String?
            if privacy {
                let s = try Privacy.read(i)
                guard let h = Privacy.hide(s.hits, in: i) else { throw MovieError("Private info could not be blurred, so nothing was copied.") }
                out = h; text = s.lines.map(Privacy.redact).joined(separator: "\n")
            }
            return (mark == nil && stamp == nil ? out : Annotation.render(out, [], mark: mark, stamp: stamp) ?? out, text)
        }.value
    }

    private static func png(_ i: CGImage) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let d = NSMutableData()
            guard let w = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { throw MovieError("Could not encode the image.") }
            CGImageDestinationAddImage(w, i, nil)
            guard CGImageDestinationFinalize(w) else { throw MovieError("Could not encode the image.") }
            return d as Data
        }.value
    }

    /// Saves and shows the strip, then reads and names the capture in the background.
    @MainActor private func keep(_ img: CGImage, _ png: Data, _ n: Int, original: CGImage? = nil, privacy isPrivate: Bool = false, watermark marked: Bool = false, stamp: Stamp? = nil, date: Date = Date(), text known: String? = nil, app: String?) throws {
        let c = Capture(kind: .image, fileName: library.freeName(Library.dateName(), ext: "png"), created: date, app: app)
        try png.write(to: library.url(c), options: .atomic)
        library.add(c)
        let m = StripModel(id: c.id, isVideo: false, title: "Screenshot")
        m.thumbnail = Self.small(img)
        m.url = { [weak self] in self?.library.item(c.id).map { self!.library.url($0) } }
        // Edits start from the untouched image, so either mode can still be switched off.
        m.onEdit = { [weak self] in self?.strip.hide(); self?.edit(c, original ?? img, privacy: isPrivate, watermark: marked, stamped: stamp != nil) }
        m.onRedact = { [weak self, weak m] in
            guard let self, let m else { return }
            let found = m.secrets, n = started
            m.secrets = 0; m.note = nil; m.title = "Blurring private info"; m.progress = 0.5   // it can't be dragged out until it is safe
            Task { @MainActor in
                do {
                    let (out, _) = try await Self.finish(original ?? img, privacy: true, watermark: marked, stamp: stamp), png = try await Self.png(out)
                    guard self.library.item(c.id) != nil else { return }
                    self.copy(n) { Clipboard.copy(png: png) }
                    if let u = m.url() { try png.write(to: u, options: .atomic) }
                    self.library.update(c.id) { $0.text = Privacy.redact($0.text) }
                    m.text = Privacy.redact(m.text); m.thumbnail = Self.small(out); m.progress = nil; m.note = "Blurred and copied"
                    m.onEdit = { [weak self] in self?.strip.hide(); self?.edit(c, original ?? img, privacy: true, watermark: marked, stamped: stamp != nil) }
                } catch { m.progress = nil; m.secrets = found; self.alert("Couldn't blur the screenshot", error.localizedDescription) }
            }
        }
        m.onPin = { [weak self, weak m] in self?.pin(file: m?.url()) }
        m.onTrash = { [weak self] in self?.trash(c.id) }
        if n == started { strip.show(m) }
        Task { @MainActor in
            var text = known ?? ""
            if known == nil {
                guard let lines = try? await TextScanner.scan(original ?? img) else { return }
                text = lines.map(\.text).joined(separator: "\n"); m.secrets = lines.flatMap(\.sensitive).count
            }
            m.text = text
            library.update(c.id) { $0.text = text }
            defer { label() }
            // File names travel with the file, so they never carry private info either.
            await name(c.id, text: Privacy.redact(text), app: app, video: false, strip: m)
        }
    }

    /// What the card needs, rather than a picture as large as the screen for as long as it is there.
    private static func small(_ i: CGImage) -> NSImage {
        let w = CGFloat(i.width), h = CGFloat(i.height), k = min(1, max(400 / w, 300 / h))
        guard k < 1, let c = CGContext(data: nil, width: max(1, Int(w * k)), height: max(1, Int(h * k)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return NSImage(cgImage: i, size: .zero) }
        c.interpolationQuality = .high
        c.draw(i, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return NSImage(cgImage: c.makeImage() ?? i, size: .zero)
    }

    /// Notes what each capture might be called, one at a time and never while recording, so
    /// it can be found by meaning. Catches up on older ones too.
    private var labelling = false
    @MainActor private func label() {
        guard !labelling, Naming.modelAvailable else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil { return }
        #endif
        labelling = true
        Task(priority: .utility) { @MainActor in
            defer { labelling = false }
            while let c = library.items.first(where: { $0.labels == nil && !$0.text.isEmpty }) {
                while session != nil || scroll != nil { try? await Task.sleep(for: .seconds(2)) }
                guard let l = await Meaning.labels(for: Privacy.redact(c.text)) else { return }
                library.update(c.id) { $0.labels = l }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    @MainActor @discardableResult private func name(_ id: UUID, text: String, app: String?, video: Bool, strip m: StripModel) async -> URL? {
        let was = library.item(id)?.fileName
        guard Settings.autoName, let n = await Naming.suggest(text: text, app: app, isVideo: video) else { return nil }
        library.update(id) { $0.summary = n.summary }
        guard !m.handedOff, library.item(id)?.fileName == was else { return nil }   // you named it yourself meanwhile
        let u = library.rename(id, to: n.title)
        m.title = n.title
        return u
    }

    // MARK: From the iPhone

    /// Saved first, so nothing can be lost, then finished in the background. The clipboard stays as it is.
    @MainActor private func arrived(_ p: Handover.Parcel, _ files: [URL]) throws {
        let fm = FileManager.default, sent = p.capture
        // Sent before: this is another version, and the one here may have been worked on.
        let known = library.item(sent.id) != nil || fm.fileExists(atPath: library.masterURL(sent.id).path)
        let name = Library.safeName((sent.fileName as NSString).deletingPathExtension)
        var c = Capture(id: known ? UUID() : sent.id, kind: sent.kind, fileName: library.freeName(name, ext: sent.kind == .video ? "mp4" : "png"), created: sent.created, app: nil)
        c.summary = sent.summary
        c.text = p.edits?.isPrivate == true || p.recording?.isPrivate == true ? Privacy.redact(sent.text) : sent.text
        let m = StripModel(id: c.id, isVideo: c.kind == .video, title: "From iPhone")
        m.url = { [weak self] in self?.library.item(c.id).map { self!.library.url($0) } }
        m.onTrash = { [weak self] in self?.trash(c.id) }
        if var r = p.recording {
            r.id = c.id
            try library.save(r)
            try fm.moveItem(at: files[0], to: library.masterURL(c.id))
            library.add(c); library.markStale(c.id, true)
            m.onEdit = { [weak self] in self?.strip.hide(); self?.editVideo(c.id) }
            m.progress = 0; present(m)
            // Kept with the phone's blur until the Mac's own is there.
            if p.needsBlur { r.masks = nil }
            Task { @MainActor [r] in await finishVideo(r, c, m) }
        } else if let e = p.edits {
            guard let s = CGImageSourceCreateWithURL(files[0] as CFURL, nil), let small = Picture.load(s, side: 600) else { throw MovieError("The Mac couldn't open this picture.") }
            try fm.createDirectory(at: library.originalURL(c.id).deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(e).write(to: library.editsURL(c.id), options: .atomic)
            try fm.moveItem(at: files[1], to: library.originalURL(c.id))
            try fm.moveItem(at: files[0], to: library.url(c))
            library.add(c)
            if p.needsBlur { library.markStale(c.id, true) }
            m.text = c.text; m.thumbnail = NSImage(cgImage: small, size: .zero)
            m.onEdit = { [weak self] in self?.strip.hide(); self?.editPicture(c) }
            m.onPin = { [weak self, weak m] in self?.pin(file: m?.url()) }
            if p.needsBlur { m.title = "Blurring private info"; m.progress = 0.5; Task { @MainActor in await blurAgain(c, m) } }
            present(m); label()
        }
        log.notice("capture arrived from a device")
    }
    /// Never over a recording, the capture bar or something still being saved. It is in Captures either way.
    private func present(_ m: StripModel) {
        guard session == nil, scroll == nil, !overlay.visible, strip.model?.progress == nil else { return }
        strip.show(m)
    }
    /// The iPhone couldn't look for names, but this Mac can.
    @MainActor private func blurAgain(_ c: Capture, _ m: StripModel) async {
        do {
            try await remake(c.id)
            guard let now = library.item(c.id) else { return }
            if let s = CGImageSourceCreateWithURL(library.url(now) as CFURL, nil), let i = Picture.load(s, side: 600) { m.thumbnail = NSImage(cgImage: i, size: .zero) }
            m.title = "From iPhone"; m.progress = nil
        } catch {
            guard library.item(c.id) != nil else { return }
            if strip.model === m { strip.hide() }
            alert("Names may still be visible", "The iPhone couldn't look for names in “\(title(c.id))”, and the Mac couldn't blur it again. Check it before you share it. \(error.localizedDescription)")
        }
    }
    @MainActor private func finishVideo(_ sent: Recording, _ c: Capture, _ m: StripModel) async {
        var r = sent
        let master = library.masterURL(c.id), turn = claim(c.id)
        do {
            if r.isPrivate, r.masks == nil {
                m.title = "Blurring private info"
                r.masks = try await masks(r) { p in if m.progress != nil { m.progress = p * 0.6 } }
            }
            if r.hasCleanVoice { try await VoiceCleaner.clean(master: master, duration: r.duration, to: VoiceCleaner.url(for: master)) }
            do {
                try await export(c.id, r, turn) { p in DispatchQueue.main.async { if let was = m.progress { m.progress = max(was, p) } } }
            } catch is CancellationError {}   // deleted, or finished from its editor
            guard let u = m.url() else { return }
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.maximumSize = CGSize(width: 300, height: 300)
            if let i = try? await g.image(at: .zero).image { m.thumbnail = NSImage(cgImage: i, size: .zero) }
            m.progress = nil; m.title = "From iPhone"
            if r.hasMic { _ = try? await transcript(c.id) }
            label()
        } catch {
            guard library.item(c.id) != nil else { return }
            if strip.model === m { strip.hide() }
            alert("Couldn't finish the video from your iPhone", "It is in Captures, where you can open it and save it again. \(error.localizedDescription)")
        }
    }
    /// A picture that was worked on opens with its marks still separate, others as they are.
    private func editPicture(_ c: Capture) { edit(c, nil) }
    private func edit(_ c: Capture, _ original: CGImage?, privacy: Bool = false, watermark: Bool = false, stamped: Bool = false) {
        let key = "image-\(c.id)"
        if let w = windows[key] { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        Task { @MainActor in
            await keeping[c.id]?.value   // still being saved from the last time
            guard let c = library.item(c.id) else { return }
            if let d = try? Data(contentsOf: library.editsURL(c.id)), let e = try? JSONDecoder().decode(ImageEdits.self, from: d), let i = Self.original(library.originalURL(c.id), e) {
                annotate(i, id: c.id, privacy: e.isPrivate, watermark: e.watermark, stamped: e.stamp, marks: e.marks, crop: e.crop, language: e.language); return
            }
            if let original { annotate(original, id: c.id, privacy: privacy, watermark: watermark, stamped: stamped); return }
            guard let src = CGImageSourceCreateWithURL(library.url(c) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else { alert("That file has moved", "\(c.fileName) is no longer in the Grab folder."); return }
            annotate(i, id: c.id)
        }
    }

    private func annotate(_ img: CGImage, id: UUID, privacy: Bool = false, watermark: Bool = false, stamped: Bool = false, marks: [Annotation] = [], crop: CGRect? = nil, language: String? = nil) {
        let key = "image-\(id)"
        if let w = windows[key] { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let m = AnnotateModel(base: img, privacy: privacy, watermark: watermark, stamped: stamped, date: library.item(id)?.created ?? Date())
        m.begin(marks, crop, language)
        pictures[id] = m
        let canvas = AnnotateCanvas(m)
        m.onCopy = { [weak self] out in
            Task { @MainActor in
                guard let png = try? await Self.png(out) else { return }
                Clipboard.copy(png: png); self?.windows[key]?.close()
            }
        }
        m.onPin = { [weak self] out in self?.pin(out); self?.windows[key]?.close() }
        m.onSave = { [weak self, weak m] out in
            Task { @MainActor in
                do { let png = try await Self.png(out); Clipboard.copy(png: png); if let self { try self.keep(out, png, self.next(), app: nil) }; m?.leaveAsIs = true; self?.windows[key]?.close() }
                catch { self?.alert("Couldn't save the copy", error.localizedDescription) }
            }
        }
        let k = (NSScreen.main?.backingScaleFactor ?? 2)
        let size = CGSize(width: min(max(CGFloat(img.width) / k + 60, 960), 1300), height: min(max(CGFloat(img.height) / k + 182, 480), 900))
        show(key, title(id), size, AnnotateView(m: m, canvas: canvas))
        windows[key]?.makeFirstResponder(canvas)
    }
    /// On closing the editor: the marks stay changeable, and the picture in Captures gets them.
    private var keeping: [UUID: Task<Void, Never>] = [:]
    @MainActor private func keepEdits(_ id: UUID, _ m: AnnotateModel) async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["GRAB_SNAP"] != nil, ProcessInfo.processInfo.environment["GRAB_PART"] != "keep" { return }
        #endif
        guard m.isChanged, library.item(id) != nil else { return }
        saving += 1; defer { saving -= 1 }
        library.markStale(id, true)
        var e = m.edits
        if m.translating { e.language = nil }   // it was closed before that was done
        do {
            let to = library.originalURL(id), i = m.original
            e.isFullSize = (try? Data(contentsOf: library.editsURL(id))).flatMap { try? JSONDecoder().decode(ImageEdits.self, from: $0) }.map { $0.isFullSize ?? false } ?? true
            if !FileManager.default.fileExists(atPath: to.path) {
                try await Task.detached(priority: .userInitiated) { try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true); try Picture.write(i, to: to) }.value
            }
            guard library.item(id) != nil else { try? FileManager.default.removeItem(at: to); return }
            try JSONEncoder().encode(e).write(to: library.editsURL(id), options: .atomic)
            if e.isPrivate { library.update(id) { $0.text = Privacy.redact($0.text) } }
            // A translation is only in the editor, so what it shows is used as it is.
            if e.language != nil, let out = await m.result() { try await put(out, id) } else { try await remake(id) }
        } catch is CancellationError {} catch { alert("“\(title(id))” couldn't be finished", "Your changes are kept. Open it again to try once more. \(error.localizedDescription)") }
    }

    // MARK: Recording

    /// The camera is live from the moment it is turned on, so you can see yourself and move
    /// it into place before anything is recorded.
    private var camera: CameraBubble?, askingForCamera = false
    private static var realCamera: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["GRAB_SNAP"] == nil
        #else
        return true
        #endif
    }
    private func syncCamera() {
        guard !askingForCamera else { return }
        guard overlay.visible, overlay.mode == .record, Settings.camera else { camera?.close(); camera = nil; return }
        if let c = camera { c.hidesRoom = Settings.cameraRoom; if c.shape != Settings.cameraShape { c.change(shape: Settings.cameraShape) }; return }
        if Self.realCamera, AVCaptureDevice.authorizationStatus(for: .video) != .authorized || AVCaptureDevice.default(for: .video) == nil {
            // The question from macOS would be hidden behind the capture sheet.
            askingForCamera = true; overlay.hide()
            Task { @MainActor in
                let ok = await device(.video, "camera")
                askingForCamera = false
                if ok != true { Settings.camera = false }
                if ok != nil { overlay.show(.record) }
            }
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main, let c = CameraBubble(on: s) else { return }
        camera = c; c.show()
    }

    /// macOS calls watching for shortcuts Input Monitoring and asks you to allow it.
    private func askForKeys() {
        guard !KeyWatcher.allowed else { return }
        overlay.hide()
        Task { @MainActor in if await keysAllowed(cancel: "Not Now") == true { overlay.show(.record) } }
    }
    /// False means go on without them, nil that System Settings was opened instead.
    @MainActor private func keysAllowed(cancel: String) async -> Bool? {
        if KeyWatcher.allowed { return true }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Allow showing shortcuts"
        a.informativeText = "Turn on Grab under Privacy & Security → Input Monitoring, then open it again.\n\nOnly shortcuts such as ⌘K are shown. What you type is never kept, and passwords can't be seen."
        a.addButton(withTitle: "Open System Settings"); a.addButton(withTitle: cancel)
        guard a.runModal() == .alertFirstButtonReturn else { Settings.keys = false; return false }
        CGRequestListenEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        return nil
    }

    private func record(_ t: Target, camera wanted: Bool? = nil) {
        busy = true
        // Already running from the preview, so there is nothing to wait for.
        var bubble = camera; camera = nil
        Task { @MainActor in
            defer { busy = false; bubble?.close() }
            var mic = Settings.mic, cam = wanted ?? Settings.camera
            if mic { guard let ok = await device(.audio, "microphone") else { return }; mic = ok }
            if cam, bubble == nil, Self.realCamera { guard let ok = await device(.video, "camera") else { return }; cam = ok }
            if Settings.keys, await keysAllowed(cancel: "Record Without Them") == nil { return }
            strip.hide()
            let id = UUID()
            if cam, bubble == nil, let screen = NSScreen.main {
                bubble = CameraBubble(on: screen)
                if bubble == nil { alert("Couldn't use the camera", "Another app may be using it."); return }
            }
            if !cam { bubble?.close(); bubble = nil }
            let s = RecordingSession(id: id, target: t, url: library.masterURL(id), mic: mic, systemAudio: Settings.systemAudio, camera: bubble, privacy: Settings.privacy)
            bubble = nil   // the recording closes it
            let h = RecordingHUD(hasMic: mic, near: t.frame)
            h.model.onStop = { [weak self] in Task { @MainActor in await self?.finishRecording() } }
            s.controls = { [weak h] in h?.frame }
            h.model.onTool = { [weak h, weak s] in h?.model.tool = $0; s?.pick($0) }
            s.onToolDone = { [weak h] in h?.model.onTool(nil) }
            h.model.onMute = { [weak h, weak s] in guard let h else { return }; h.model.muted.toggle(); s?.setMuted(h.model.muted) }
            s.onLevel = { [weak h] in h?.model.level = $0 }
            s.onFailure = { [weak self] e in
                // Save what was captured, for example when the recorded window was closed.
                log.error("recording interrupted: \(e.localizedDescription)")
                Task { @MainActor in await self?.finishRecording() }
            }
            do {
                // Noted first, so a recording that is cut short can be found again, with its blur.
                var r = Recording(id: id, duration: 0, hasMic: mic, hasSystemAudio: Settings.systemAudio)
                r.isUnfinished = true; r.isPrivate = s.privacy; r.startedAt = Date(); r.hasWatermark = s.dressing.mark != nil; r.hasStamp = s.dressing.stamp != nil
                try library.begin(r)
                try await s.start()
                session = s; hud = h
                h.startClock(); setIcon(recording: true)
                muteKey.register(code: kVK_ANSI_M, mods: controlKey | optionKey)
            } catch { h.close(); await s.cancel(); library.drop(id); alert("Couldn't start recording", error.localizedDescription) }
        }
    }

    /// Says so when the camera or microphone can't be used, rather than recording without it.
    /// Nil means don't record.
    @MainActor private func device(_ type: AVMediaType, _ name: String) async -> Bool? {
        let granted = await AVCaptureDevice.requestAccess(for: type)
        if granted, AVCaptureDevice.default(for: type) != nil { return true }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = granted ? "No \(name) found" : "Allow the \(name)"
        a.informativeText = granted ? "Connect one, or record without it." : "Turn on Grab under Privacy & Security → \(name.capitalized), then record again."
        a.addButton(withTitle: granted ? "Cancel" : "Open System Settings"); a.addButton(withTitle: "Record Without It")
        if a.runModal() == .alertSecondButtonReturn { return false }
        if !granted { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(type == .video ? "Camera" : "Microphone")")!) }
        return nil
    }

    private func endRecordingUI() { session = nil; hud?.close(); hud = nil; muteKey.unregister(); setIcon(recording: false) }

    @MainActor private func finishRecording() async {
        guard let s = session else { return }
        let t0 = CACurrentMediaTime(), n = next()
        saving += 1
        var listed = false
        func isListed() { if !listed { listed = true; saving -= 1 } }
        defer { isListed() }
        // Something to see at once. Never the unblurred picture when private info is to be hidden.
        let still = s.privacy ? nil : s.still()
        endRecordingUI()
        let m = StripModel(id: s.id, isVideo: true, title: "Saving")
        m.progress = 0; m.thumbnail = still.map { NSImage(cgImage: $0, size: .zero) }; m.showsProgress = still == nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak m] in m?.showsProgress = true }
        if n == started { strip.show(m) }   // never over a newer capture's card
        do {
            var r = try await s.stop()
            var drawn = s.finished
            // Private info is only known in full at the end.
            if r.isPrivate, r.masks?.isEmpty != true, let u = drawn { try? FileManager.default.removeItem(at: u); drawn = nil }
            try library.save(r)
            var app: String?
            if case .window(_, _, let a) = s.target { app = a }
            let c = Capture(id: r.id, kind: .video, fileName: library.freeName(Library.dateName(), ext: "mp4"), app: app)
            m.url = { [weak self] in self?.library.item(c.id).map { self!.library.url($0) } }
            m.onEdit = { [weak self] in self?.strip.hide(); self?.editVideo(c.id) }
            m.onTrash = { [weak self] in self?.trash(c.id) }
            // Listed first: if anything below fails, the recording can still be opened and exported.
            library.add(c); library.markStale(c.id, true); isListed()
            let turn = claim(c.id)
            // Already done while recording, unless the Mac couldn't keep up.
            let late = r.isPrivate && r.masks == nil
            if late {
                m.title = Recognizer.isReady ? "Blurring private info" : "Setting up blur, first time only"
                r.masks = try await masks(r) { p in if m.progress != nil { m.progress = p * 0.6 } }
            }
            let from = late ? 0.6 : 0
            do {
                try await export(c.id, r, turn, mark: s.dressing.mark, stamp: s.dressing.stamp ?? Settings.stamp(), picture: drawn) { p in
                    DispatchQueue.main.async { if m.progress != nil { m.progress = from + p * (1 - from) } }
                }
                if let u = m.url() { copy(n) { Clipboard.copy(file: u) } }
            } catch is CancellationError {}   // deleted, or finished from its editor
            guard let done = m.url() else { return }
            m.progress = nil; m.title = "Recording"
            log.info("recording ready in \((CACurrentMediaTime() - t0) * 1000, format: .fixed(precision: 0)) ms, finished on the way: \(s.finished != nil)")
            if m.thumbnail == nil {
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: done)); g.maximumSize = CGSize(width: 300, height: 300)
                if let i = try? await g.image(at: .zero).image { m.thumbnail = NSImage(cgImage: i, size: .zero) }
            }

            guard r.hasMic else { return }
            Task { @MainActor in
                guard let words = try? await transcript(c.id), !words.isEmpty else { return }
                defer { label() }
                await name(c.id, text: Privacy.redact(words.map(\.text).joined(separator: " ")), app: app, video: true, strip: m)
            }
        } catch is CancellationError {} catch {
            if strip.model === m { strip.hide() }
            alert("Couldn't save the recording", listed ? "It is in Captures, where you can open it and copy it again. \(error.localizedDescription)" : error.localizedDescription)
            // What was written until then may still be good.
            if !listed { library.live.remove(s.id); await catchUp() }
        }
    }

    /// One transcription per recording, shared by the background pass and the editor.
    @MainActor private func transcript(_ id: UUID) async throws -> [Word] {
        if let w = library.recording(id)?.words { return w }
        let url = library.masterURL(id)
        let t = transcripts[id] ?? Task {
            try await Transcriber.words(in: url, locale: Settings.locale) { s in DispatchQueue.main.async { self.editors[id]?.transcribing = s } }
        }
        transcripts[id] = t
        defer { transcripts[id] = nil }
        let words = try await t.value
        if var r = library.recording(id), r.words == nil {
            r.words = words
            try library.save(r)
            library.update(id) { $0.text = words.map(\.text).joined(separator: " ") }
            editors[id]?.r.words = words
        }
        return words
    }

    private func editVideo(_ id: UUID) {
        guard var r = library.recording(id), FileManager.default.fileExists(atPath: library.masterURL(id).path) else {
            if let c = library.item(id) { NSWorkspace.shared.open(library.url(c)) }
            return
        }
        let key = "video-\(id)"
        if let w = windows[key] { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        // Older recordings only know when they were saved, which was right after they ended.
        if r.startedAt == nil { r.startedAt = library.item(id)?.created.addingTimeInterval(-r.duration) }
        let checked = r
        let m = EditorModel(r, master: library.masterURL(id))
        editors[id] = m
        m.onSave = { [weak self, weak m] r, differs in
            guard let self, library.item(id) != nil else { return }
            if differs { library.markStale(id, true) }
            library.saveSoon(r) { m?.message = "Couldn't save your edits: \($0.localizedDescription)" }
        }
        m.onExport = { [weak self] r, p in
            guard let self else { return }
            guard library.item(id) != nil else { throw MovieError("This recording was deleted.") }
            try await export(id, r, claim(id), progress: p)
        }
        m.onDone = { [weak self] in
            guard let self, let c = library.item(id) else { return }
            library.markStale(id, false); Clipboard.copy(file: library.url(c))
        }
        m.onScan = { [weak self] p in
            guard let self else { throw CancellationError() }
            return try await masks(checked, p)
        }
        m.begin()
        if r.words == nil, r.hasMic {
            m.transcribing = "Transcribing…"
            Task { @MainActor [weak m] in
                do { _ = try await transcript(id); m?.transcribing = nil } catch { m?.transcribing = "Couldn't transcribe: \(error.localizedDescription)" }
            }
        }
        show(key, title(id), CGSize(width: 1180, height: 760), EditorView(m: m))
    }

    // MARK: Windows and menus

    private func title(_ id: UUID) -> String { library.item(id).map { ($0.fileName as NSString).deletingPathExtension } ?? "Capture" }

    private func show<V: View>(_ key: String, _ title: String, _ size: CGSize, _ view: V, resizable: Bool = true) {
        if windows[key] == nil {
            let w = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: resizable ? [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView] : [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.title = title; w.delegate = self
            w.identifier = NSUserInterfaceItemIdentifier(key)
            let host = NSHostingController(rootView: view)
            // Real window toolbars, so the system supplies the glass, grouping and scroll edges.
            host.sceneBridgingOptions = [.toolbars]
            host.sizingOptions = [.minSize]
            w.contentViewController = host
            w.toolbarStyle = .unified
            w.setContentSize(size); w.center()
            windows[key] = w
        }
        NSApp.activate()
        windows[key]?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow, let key = w.identifier?.rawValue else { return }
        // Let go of the images and players once nothing shows them.
        if key.hasPrefix("video-"), let id = UUID(uuidString: String(key.dropFirst(6))), let m = editors[id] {
            m.player.replaceCurrentItem(with: nil); editors[id] = nil
            library.flush()
            // The video in Captures gets the changes too, also when they weren't copied.
            Task { @MainActor in
                while m.progress != nil { try? await Task.sleep(for: .milliseconds(100)) }
                if library.stale.contains(id) { whenReady(id) { _ in } }
            }
        }
        if key.hasPrefix("image-"), let id = UUID(uuidString: String(key.dropFirst(6))), let m = pictures[id] {
            pictures[id] = nil
            keeping[id] = Task { @MainActor in await keepEdits(id, m); keeping[id] = nil }
        }
        if key == "settings" { settings?.cancel(); settings = nil }
        if key == "library" { libraryModel = nil; library.endSearch() }
        if key == "phone" { phone.hideCode() }
        windows[key] = nil
        DispatchQueue.main.async { w.contentViewController = nil }
    }

    @objc private func showLibrary() {
        let m = libraryModel ?? LibraryModel(library)
        libraryModel = m
        Task { @MainActor in label() }
        m.open = { [weak self] c in
            guard let self else { return }
            if c.kind == .video { editVideo(c.id); return }
            editPicture(c)
        }
        m.pin = { [weak self] c in self?.whenReady(c.id) { self?.pin(file: $0) } }
        m.copy = { [weak self] c in self?.whenReady(c.id) { u in if c.kind == .image, let d = try? Data(contentsOf: u) { Clipboard.copy(png: d) } else { Clipboard.copy(file: u) } } }
        m.trash = { [weak self] c in self?.trash(c.id) }
        m.rename = { [weak self] c, name in
            guard let self, let u = library.rename(c.id, to: name) else { return }
            if u.lastPathComponent == c.fileName { alert("Couldn't rename it", "Check that the file is still in the Grab folder."); return }
            for k in ["video", "image"] { windows["\(k)-\(c.id)"]?.title = title(c.id) }
        }
        show("library", "Captures", CGSize(width: 900, height: 600), LibraryView(m: m))
    }
    @objc private func showSettings() {
        if let w = windows["settings"] { NSApp.activate(); w.makeKeyAndOrderFront(nil); return }
        let m = SettingsModel(); settings = m
        m.suspend = { [weak self] in self?.hotkey.unregister() }
        m.apply = { [weak self] code, mods in
            guard let self else { return false }
            if hotkey.register(code: code, mods: mods) { Settings.keyCode = code; Settings.keyMods = mods; buildMenus(); return true }
            hotkey.register(code: Settings.keyCode, mods: Settings.keyMods); return false
        }
        show("settings", "Settings", CGSize(width: 440, height: 640), SettingsView(m: m), resizable: false)
    }
    @objc private func showPhone() {
        phone.showCode()
        show("phone", "Connect iPhone", CGSize(width: 360, height: 420), PhoneView(m: phone), resizable: false)
        windows["phone"]?.sharingType = .none   // the code is a key, so it stays out of screenshots
    }
    @objc private func menuShot() { guard !busy, allowed() else { return }; overlay.show(.shot) }
    @objc private func menuScroll() { guard !busy, allowed() else { return }; overlay.show(.scroll) }
    @objc private func menuRecord() { guard !busy, allowed() else { return }; overlay.show(.record) }
    @objc private func stopFromMenu() { Task { @MainActor in await finishRecording() } }

    private func setIcon(recording: Bool) {
        let b = status.button
        b?.image = NSImage(systemSymbolName: recording ? "stop.circle.fill" : "camera.viewfinder", accessibilityDescription: recording ? "Stop recording" : "Grab")
        b?.contentTintColor = recording ? .systemRed : nil
        // While recording, one click on the icon stops.
        if recording { status.menu = nil; b?.target = self; b?.action = #selector(stopFromMenu) } else { b?.action = nil; status.menu = statusMenu }
    }
    private var statusMenu = NSMenu()
    private func buildMenus() {
        let s = NSMenu()
        for (title, icon, action) in [("Screenshot", "camera.viewfinder", #selector(menuShot)), ("Scrolling Screenshot", "arrow.up.and.down.text.horizontal", #selector(menuScroll)), ("Record", "record.circle", #selector(menuRecord)), ("", "", nil),
                                      ("Captures", "square.grid.2x2", #selector(showLibrary)), ("Connect iPhone…", "iphone", #selector(showPhone)), ("Settings…", "gearshape", #selector(showSettings)), ("", "", nil)] as [(String, String, Selector?)] {
            guard let a = action else { s.addItem(.separator()); continue }
            let i = NSMenuItem(title: title, action: a, keyEquivalent: "")
            i.target = self; i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            if action == #selector(showSettings) { i.keyEquivalent = "," }
            s.addItem(i)
        }
        let key = HotKey.describe(code: Settings.keyCode, mods: Settings.keyMods)
        s.items[0].badge = NSMenuItemBadge(string: key)
        s.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusMenu = s
        if session == nil { status.menu = s }

        // Never visible for a menu bar app, but it is what makes ⌘C, ⌘Z and ⌘W work.
        let main = NSMenu()
        func sub(_ t: String, _ items: [(String, Selector, String)]) {
            let i = NSMenuItem(), m = NSMenu(title: t)
            for (n, a, k) in items { m.addItem(NSMenuItem(title: n, action: a, keyEquivalent: k)) }
            i.submenu = m; main.addItem(i)
        }
        sub("Grab", [("Settings…", #selector(showSettings), ","), ("Quit Grab", #selector(NSApplication.terminate(_:)), "q")])
        sub("File", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Save copy", #selector(AnnotateCanvas.saveDocument(_:)), "s")])
        sub("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        sub("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
    }

    private func alert(_ title: String, _ text: String) {
        log.error("\(title): \(text)")
        #if DEBUG
        if ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil { print("CHECK alert: \(title): \(text)"); return }
        #endif
        NSApp.activate()
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }
}

#if DEBUG
/// GRAB_SNAP=/dir opens every screen on the current library, saves pictures of
/// this app's own windows (which needs no permission), and quits.
extension AppDelegate {
    @MainActor func snapshotEverything(to dir: URL) async {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let grab = unsafeBitCast(sym, to: Fn.self)
        func snap(_ name: String, _ w: NSWindow?) async {
            guard let w else { print("SNAP \(name): no window"); return }
            try? await Task.sleep(for: .milliseconds(1300))
            guard let i = grab(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue(), let d = try? await Self.png(i) else { print("SNAP \(name): failed"); return }
            try? d.write(to: dir.appendingPathComponent("\(name).png")); print("SNAP \(name) \(i.width)x\(i.height)")
        }
        typealias ListFn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let grabList = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"), to: ListFn.self)
        func snapOver(_ name: String, _ w: NSWindow?, with front: NSWindow? = nil) async {
            guard let w else { print("SNAP \(name): no window"); return }
            let back = NSWindow(contentRect: w.frame, styleMask: .borderless, backing: .buffered, defer: false)
            back.isReleasedWhenClosed = false; back.level = NSWindow.Level(w.level.rawValue - 1)
            back.contentView = NSHostingView(rootView: LinearGradient(colors: [.orange, .pink, .indigo, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(Text(String(repeating: "Lorem ipsum dolor sit amet ", count: 200)).foregroundStyle(.white)))
            back.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(1300))
            var ids: [UnsafeRawPointer?] = ([front, w, back].compactMap { $0 }).map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
            let r = Geometry.flip(w.frame, primaryHeight: Capturer.primaryHeight)
            if let a = CFArrayCreate(nil, &ids, ids.count, nil), let i = grabList(r, a, 0)?.takeRetainedValue(), let d = try? await Self.png(i) { try? d.write(to: dir.appendingPathComponent("\(name).png")); print("SNAP \(name) \(i.width)x\(i.height)") }
            back.close()
        }
        func panel() -> NSWindow? { NSApp.windows.last { $0 is OverlayPanel && $0.isVisible } }
        if ProcessInfo.processInfo.environment["GRAB_PART"] == "phone" {
            func wait(_ s: Double, until f: () -> Bool) async { let t = CACurrentMediaTime(); while !f(), CACurrentMediaTime() - t < s { try? await Task.sleep(for: .milliseconds(100)) } }
            showPhone(); windows["phone"]?.sharingType = .readOnly
            await wait(10) { phone.receiver.isReady }
            await snap("phone-code", windows["phone"]); fflush(stdout)
            await wait(90) { !phone.peers.isEmpty }
            await snap("phone-connected", windows["phone"]); windows["phone"]?.close(); fflush(stdout)
            for k in 0..<2 {
                let n = library.items.count
                await wait(150) { library.items.count > n }
                guard library.items.count > n else { print("SNAP phone: nothing arrived"); break }
                await wait(60) { strip.model?.progress == nil }
                let c = library.items[0]; print("SNAP arrived: \(c.kind) \(c.fileName), finished \(FileManager.default.fileExists(atPath: library.url(c).path)), master \(FileManager.default.fileExists(atPath: library.masterURL(c.id).path)), strip \(strip.model?.title ?? "none")")
                await snapOver("phone-strip-\(k)", panel())
                strip.model?.onEdit(); await snap("phone-edit-\(k)", windows["\(c.kind == .video ? "video" : "image")-\(c.id)"]); fflush(stdout)
            }
            exit(0)
        }

        await Task.detached { Recognizer.prepare() }.value
        setvbuf(stdout, nil, _IOLBF, 0)
        if ProcessInfo.processInfo.environment["GRAB_PART"] == "keep" { await checkKeeping(); exit(0) }
        if ProcessInfo.processInfo.environment["GRAB_PART"] == "first" {
            for (n, allowed, asked) in [("welcome", false, false), ("welcome-asked", false, true), ("welcome-ready", true, false)] {
                let m = WelcomeModel(); m.allowed = allowed; m.asked = asked
                show("welcome", "", CGSize(width: 400, height: 470), WelcomeView(m: m), resizable: false); await snap(n, windows["welcome"]); windows["welcome"]?.close()
            }
            showLibrary(); let w = windows["library"]!, m = libraryModel!; w.makeKeyAndOrderFront(nil); try? await Task.sleep(for: .milliseconds(600))
            func key(_ code: Int, _ s: String) { for t in [NSEvent.EventType.keyDown, .keyUp] { w.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: code > 120 ? [.numericPad, .function] : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: UInt16(code))!) } }
            var opened: [String] = []; m.open = { opened.append($0.fileName) }
            key(kVK_RightArrow, "\u{F703}"); key(kVK_RightArrow, "\u{F703}"); try? await Task.sleep(for: .milliseconds(300)); key(kVK_Return, "\r"); try? await Task.sleep(for: .milliseconds(300))
            print("FIRST arrows and Return open the second: \(opened == [library.items.dropFirst().first?.fileName ?? ""]) \(opened)"); await snap("library-keys", w)
            let c = library.items[0]; m.rename(c, "Board demo"); print("FIRST renamed: \(library.item(c.id)!.fileName), file there: \(FileManager.default.fileExists(atPath: library.url(library.item(c.id)!).path))")
            let again = library.rename(c.id, to: "Board demo")!; print("FIRST same name stays: \(again.lastPathComponent)")
            for t in ["Undo", "Redo", "Settings…", "Minimize"] { let i = NSApp.mainMenu!.items.compactMap { $0.submenu?.item(withTitle: t) }.first; print("FIRST menu \(t): \(i?.keyEquivalent ?? "missing")") }
            exit(0)
        }
        // Two halves that can run side by side.
        let part = ProcessInfo.processInfo.environment["GRAB_PART"] ?? "words"
        if ProcessInfo.processInfo.environment["GRAB_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if part == "editor" {
            guard let v = library.items.first(where: { $0.kind == .video }), var r = library.recording(v.id), let page = NSImage(contentsOfFile: ProcessInfo.processInfo.environment["GRAB_PAGE"] ?? "")?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("SNAP no page"); exit(1) }
            let before = r, w = page.width & ~1, h = page.height & ~1, u = library.masterURL(v.id), ci = CIContext()
            var pb: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb); ci.render(CIImage(cgImage: page), to: pb!)
            try? FileManager.default.removeItem(at: u)
            do {
                let mw = try MovieWriter(url: u, width: w, height: h, h264: false, fps: 30, systemAudio: false, mic: false), f = try CMVideoFormatDescription(imageBuffer: pb!)
                for i in 0..<240 { mw.append(try CMSampleBuffer(imageBuffer: pb!, formatDescription: f, sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(i + 30), timescale: 30), decodeTimeStamp: .invalid)), to: .video); try await Task.sleep(for: .milliseconds(6)) }
                r.duration = try await mw.finish(at: CMTime(value: 270, timescale: 30))
            } catch { print("SNAP page video: \(error)") }
            r.trim = Span(0, r.duration); r.hasWatermark = false; r.isPrivate = false; r.hasStamp = false; r.zooms = nil; r.hasMic = true; r.showStrokes = true
            r.clicks = [Click(point: CGPoint(x: 0.75, y: 0.3), time: 5.2), Click(point: CGPoint(x: 0.6, y: 0.4), time: 5.9)]; r.cursor = [CursorSample(point: CGPoint(x: 0.25, y: 0.3), time: 0)]; r.keys = [KeyPress("⌘K", at: 3)]
            r.strokes = [Stroke(kind: .arrow, points: [CGPoint(x: 0.6, y: 0.8), CGPoint(x: 0.4, y: 0.55)], times: [2.2, 2.6], until: 4), Stroke(kind: .box, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.3)], times: [3, 3.3], until: 5, color: Ink.all[3].1)]
            try? library.save(r)
            var t0 = CACurrentMediaTime(); editVideo(v.id); let m = editors[v.id]!, win = windows["video-\(v.id)"]!
            func ms() -> Int { Int((CACurrentMediaTime() - t0) * 1000) }
            while m.player.currentItem?.status != .readyToPlay, ms() < 4000 { try? await Task.sleep(for: .milliseconds(2)) }
            print("SNAP editor ready to play in \(ms()) ms"); while m.film.isEmpty, ms() < 4000 { try? await Task.sleep(for: .milliseconds(5)) }; print("SNAP film of \(m.film.count) in \(ms()) ms")
            await snap("editor", win)
            m.zoomsToClicks = true; m.seek(source: 0.6); try? await Task.sleep(for: .milliseconds(300))
            let item = m.player.currentItem; t0 = CACurrentMediaTime(); m.addZoom(); print("SNAP zoom added in \(ms()) ms: \(m.r.zooms!.map { "\(String(format: "%.2f-%.2f", $0.start, $0.end)) at \($0.point) \($0.scale)" })")
            await snap("editor-zoom", win); print("SNAP same video kept: \(item === m.player.currentItem)")
            func find(_ x: NSView?) -> FocusView? { x.flatMap { x in x as? FocusView ?? x.subviews.lazy.compactMap(find).first } }
            if let f = find(win.contentView) {
                func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: f.convert(CGPoint(x: p.x * f.bounds.width, y: p.y * f.bounds.height), to: nil), modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
                func drag(_ a: CGPoint, _ b: CGPoint) { f.mouseDown(with: e(.leftMouseDown, a)); f.mouseDragged(with: e(.leftMouseDragged, b)); f.mouseUp(with: e(.leftMouseUp, b)) }
                let z = m.focus!.frame; drag(CGPoint(x: z.midX, y: z.midY), CGPoint(x: z.midX + 0.2, y: z.midY + 0.1)); let y = m.focus!.frame
                drag(CGPoint(x: y.maxX, y: y.maxY), CGPoint(x: y.maxX - 0.15, y: y.maxY - 0.15)); print("SNAP frame \(z) moved to \(y) then made \(m.focus!.frame), undo steps \(m.canUndo)")
            } else { print("SNAP no frame") }
            await snap("editor-focus", win)
            m.togglePlay(); try? await Task.sleep(for: .milliseconds(500)); print("SNAP playing \(m.playing), frame hidden \(m.focus == nil)"); await snap("editor-playing", win); m.togglePlay()
            m.select(.mark(m.r.strokes[0].id)); m.r.trim = Span(0.4, 7.2); m.r.showClicks = true; try? await Task.sleep(for: .milliseconds(300)); await snap("editor-mark", win)
            let n = m.r.strokes.count; _ = m.key(51); print("SNAP Delete removes the mark: \(n - m.r.strokes.count), undo brings it back: \({ m.undo(); return m.r.strokes.count == n }())")
            t0 = CACurrentMediaTime(); await m.export(); print("SNAP exported in \(ms()) ms: \(m.message ?? "ok")")
            win.setContentSize(CGSize(width: 820, height: 560)); await snap("editor-small", win)
            win.close(); try? library.save(before); exit(0)
        }
        if part == "face" {
            for shape in CameraBubble.Shape.allCases {
                Settings.cameraShape = shape
                guard let c = CameraBubble(on: NSScreen.screens[0]) else { continue }
                c.hidesRoom = true; c.show(); try? await Task.sleep(for: .seconds(2.5)); await snapOver("face-\(shape.rawValue)", panel()); c.close()
            }
            exit(0)
        }
        if part == "words" {
        showLibrary(); try? await Task.sleep(for: .seconds(5)); await snap("library", windows["library"])
        for q in ["invoice page", "tutorial"] { libraryModel?.query = q; print("SNAP search \(q): found \(libraryModel!.results.map(\.fileName)), related \(libraryModel!.related.map(\.fileName))") }
        await snap("library-none", windows["library"]); libraryModel?.query = "billing"; await snap("library-related", windows["library"]); libraryModel?.query = ""
        print("SNAP labels: \(library.items.map { $0.labels ?? ["none"] })")
        overlay.show(.record)
        let sheet = NSApp.windows.first { $0.contentView is SelectionView }; await snapOver("keys-hint", sheet)
        let press = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: true) { [weak self] _ in self?.overlay.keys.pressed("⇧⌘K") }; await snapOver("keys-bar", sheet); press.invalidate(); overlay.hide()
        do {
            let r = CGRect(x: 300, y: 180, width: 800, height: 480), f = RecordingFrame(around: r, display: NSScreen.screens[0].displayID), k = KeyPanel(); k.show("⇧⌘K ×2", over: r)
            let p = panel(); print("SNAP keys while recording at \(p?.frame ?? .zero)"); await snapOver("keys-recording", f?.window, with: p); k.close(); f?.close()
        }
        if let c = library.items.first(where: { $0.kind == .image }), let i = NSImage(contentsOf: library.url(c))?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            func host(_ v: NSView?) -> AnnotateCanvas? { v.flatMap { v in v as? AnnotateCanvas ?? v.subviews.lazy.compactMap(host).first } }
            let key = "image-\(c.id)"; annotate(i, id: c.id); try? await Task.sleep(for: .milliseconds(600))
            if let m = host(windows[key]?.contentView)?.m {
                let t0 = CACurrentMediaTime(); m.language = "es"; await snap("translating", windows[key])
                for _ in 0..<150 where m.translating { try? await Task.sleep(for: .milliseconds(100)) }
                print("SNAP translated \(m.language ?? "NO") \(m.note ?? "") in \(Int((CACurrentMediaTime() - t0) * 1000)) ms"); await snap("translated", windows[key])
                m.language = "en"; try? await Task.sleep(for: .milliseconds(700)); print("SNAP to its own language: \(m.note ?? "no note")")
            } else { print("SNAP translate: no editor") }
            windows[key]?.close()
        }
        if let v = library.items.first(where: { $0.kind == .video }), let before = library.recording(v.id) {
            editVideo(v.id); let m = editors[v.id]!; try? await Task.sleep(for: .milliseconds(500))
            m.r.hasWatermark = false; m.r.isPrivate = false; m.r.showCaptions = true; m.captionLanguage = "es"; m.writeUp(.steps); m.showsWords = true; windows["video-\(v.id)"]?.setContentSize(CGSize(width: 1080, height: 900))
            for _ in 0..<200 where m.translating || m.writing || m.r.translations == nil { try? await Task.sleep(for: .milliseconds(100)) }
            print("SNAP captions \(m.r.captions.map(\.text)); write-up \(m.r.writeUp ?? m.message ?? "NONE")")
            await snap("video-words", windows["video-\(v.id)"]); windows["video-\(v.id)"]?.close(); try? library.save(before)
        }
        exit(0)
        }
        showLibrary(); await snap("library", windows["library"])
        showSettings(); await snap("settings", windows["settings"]); windows["settings"]?.close()
        if let c = library.items.first(where: { $0.kind == .image }), let src = CGImageSourceCreateWithURL(library.url(c) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            annotate(i, id: c.id, privacy: true, watermark: true); await snap("annotate-checking", windows["image-\(c.id)"]); try? await Task.sleep(for: .seconds(1)); await snap("annotate", windows["image-\(c.id)"]); windows["image-\(c.id)"]?.close()
            for (k, w, h) in [("wide", 1600, 300), ("tall", 400, 1600)] {
                let m = StripModel(id: c.id, isVideo: false, title: "x"); m.thumbnail = i.cropping(to: CGRect(x: 0, y: 0, width: w, height: h)).map { NSImage(cgImage: $0, size: .zero) }
                strip.show(m); await snapOver("strip-\(k)", panel()); strip.hide()
            }
            do { let m = StripModel(id: c.id, isVideo: false, title: "Blurring private info"); m.progress = 0.5; strip.show(m); await snapOver("strip-wait", panel()); strip.hide() }
            do { let m = StripModel(id: c.id, isVideo: true, title: "Recording"); m.thumbnail = NSImage(cgImage: i, size: .zero); strip.show(m); await snapOver("strip-video", panel()); strip.hide() }
            for secrets in [0, 2] {
                let m = StripModel(id: c.id, isVideo: false, title: "Billing settings"); m.thumbnail = NSImage(cgImage: i, size: .zero); m.secrets = secrets
                strip.show(m); await snapOver("strip-\(secrets)", panel()); strip.hide()
            }
        }
        if let v = library.items.first(where: { $0.kind == .video }) { editVideo(v.id); await snap("video", windows["video-\(v.id)"]);
            let t = CACurrentMediaTime(); editors[v.id]?.r.isPrivate = true; editors[v.id]?.r.hasWatermark = true
            while editors[v.id]?.r.masks == nil, CACurrentMediaTime() - t < 40 { try? await Task.sleep(for: .milliseconds(50)) }
            print("SNAP video privacy check: \(editors[v.id]?.r.masks.map { "\($0.count) masks" } ?? "never finished") in \(Int((CACurrentMediaTime() - t) * 1000)) ms")
            await editors[v.id]?.export(); print("SNAP video export: \(editors[v.id]?.message ?? "ok"), copied \(editors[v.id]?.copied ?? false)")
            if let m = editors[v.id], let e = windows["video-\(v.id)"] {
                let before = m.r.strokes.count; m.use(.arrow); try? await Task.sleep(for: .milliseconds(400))
                func find(_ x: NSView?) -> CanvasView? { x.flatMap { x in x as? CanvasView ?? x.subviews.lazy.compactMap(find).first } }
                if let c = find(e.contentView) { await c.play(.arrow, from: CGPoint(x: 0.7, y: 0.8), to: CGPoint(x: 0.4, y: 0.5)); print("SNAP drawn in the editor: \(m.r.strokes.count - before), sheet \(Int(c.frame.width))x\(Int(c.frame.height)) of \(Int(c.superview?.frame.width ?? 0))x\(Int(c.superview?.frame.height ?? 0))") } else { print("SNAP no drawing sheet") }
            }
            await snap("video-modes", windows["video-\(v.id)"]); windows["video-\(v.id)"]?.close() }
        if let c = library.items.first(where: { $0.kind == .image }), let src = CGImageSourceCreateWithURL(library.url(c) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let hits = try? Privacy.scan(i) {
            let canvas = DrawingCanvas(), ci = CIContext()
            canvas.place(over: CGRect(x: 200, y: 200, width: i.width / 2, height: i.height / 2))
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, i.width, i.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            ci.render(CIImage(cgImage: i), to: pb!)
            canvas.showHidden(hits.map(\.rect), CoverImage.make(pb!, ci))
            await snapOver("live", panel()); canvas.close()
        }
        do {
            let r = CGRect(x: 300, y: 180, width: 800, height: 480), f = RecordingFrame(around: r, display: NSScreen.screens[0].displayID)
            print("SNAP full screen gets a frame: \(RecordingFrame(around: NSScreen.screens[0].frame, display: NSScreen.screens[0].displayID) != nil)")
            await snapOver("recording-area", f?.window); f?.close()
        }
        do {
            let c = DrawingCanvas(); c.place(over: CGRect(x: 200, y: 150, width: 1000, height: 620))
            for (k, a, b, t) in [(Stroke.Kind.spotlight, CGPoint(x: 0.08, y: 0.12), CGPoint(x: 0.42, y: 0.4), ""), (.box, CGPoint(x: 0.55, y: 0.12), CGPoint(x: 0.9, y: 0.4), ""), (.arrow, CGPoint(x: 0.3, y: 0.85), CGPoint(x: 0.45, y: 0.55), ""), (.arrow, CGPoint(x: 0.8, y: 0.7), CGPoint(x: 0.8, y: 0.7), ""), (.text, CGPoint(x: 0.12, y: 0.88), .zero, "This is where you sign in")] { c.pick(k); await c.view.play(k, from: a, to: b, text: t) }
            await snapOver("drawing", panel()); c.pick(nil); c.close()
        }
        if let c = library.items.first(where: { $0.kind == .image }), let i = NSImage(contentsOf: library.url(c))?.cgImage(forProposedRect: nil, context: nil, hints: nil), let w = Watermark(text: "Confidential", logo: nil, place: .everywhere), let d = try? await Self.png(w.apply(to: i)) { try? d.write(to: dir.appendingPathComponent("mark-everywhere.png")) }
        if let c = library.items.first(where: { $0.kind == .image }), let i = NSImage(contentsOf: library.url(c))?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            func find(_ v: NSView?) -> AnnotateCanvas? { v.flatMap { v in v as? AnnotateCanvas ?? v.subviews.lazy.compactMap(find).first } }
            let key = "image-\(c.id)"
            annotate(i, id: c.id); try? await Task.sleep(for: .milliseconds(500))
            if let v = find(windows[key]?.contentView), let win = windows[key] {
                v.m.tool = .step
                func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
                for p in [CGPoint(x: 60, y: 110), CGPoint(x: 60, y: 230), CGPoint(x: 560, y: 300)] { v.mouseDown(with: e(.leftMouseDown, p)); v.mouseUp(with: e(.leftMouseUp, p)) }
                for (n, t) in [Annotation.Tool.arrow, .box, .pen, .highlight, .step].enumerated() {
                    Settings.ink = Ink.all[(n + 1) % 8].1; v.m.tool = t; let y = 130 + CGFloat(n) * 50
                    v.mouseDown(with: e(.leftMouseDown, CGPoint(x: 400, y: y))); v.mouseDragged(with: e(.leftMouseDragged, CGPoint(x: 520, y: y + 30))); v.mouseUp(with: e(.leftMouseUp, CGPoint(x: 520, y: y + 30)))
                }
                print("SNAP colors: \(v.m.items.map { String($0.color.rgb, radix: 16) })"); Settings.ink = .red
                print("SNAP steps: \(v.m.items.map(\.text))"); await snap("steps", win)
                v.pin(); try? await Task.sleep(for: .milliseconds(300))
                if let p = pins.last { let was = p.frame.width; await snapOver("pin", p); p.zoom(1.3, at: CGPoint(x: p.frame.midX, y: p.frame.midY)); print("SNAP pin: \(Int(was)) wide, \(Int(p.frame.width)) after zooming, editor closed \(windows[key] == nil)"); p.close(); print("SNAP pins left: \(pins.count)") } else { print("SNAP NO PIN") }
            }
            annotate(i, id: c.id, stamped: true); await snap("stamp", windows[key]); windows[key]?.close()
            for (name, corner, mark) in [("stamp-top", Stamp.Corner.topLeft, nil), ("stamp-mark", .bottomRight, Watermark(text: "Confidential", logo: nil, place: .bottomRight))] as [(String, Stamp.Corner, Watermark?)] {
                if let o = Annotation.render(i, [], mark: mark, stamp: Stamp(corner: corner, date: Date())), let d = try? await Self.png(o) { try? d.write(to: dir.appendingPathComponent("\(name).png")) }
            }
            do {
                let p = OverlayPanel(frame: CGRect(x: 400, y: 300, width: 420, height: 170), level: .statusBar); p.contentView = NSHostingView(rootView: Form { Section("Timestamp") { StampOptions() } }.formStyle(.grouped)); p.orderFrontRegardless(); await snapOver("stamp-options", p); p.close()
            }
            for (name, v) in [("inks", AnyView(DrawTools(tool: .arrow, pick: { _ in }, custom: true, choosing: true))), ("inks-closed", AnyView(DrawTools(tool: .arrow, pick: { _ in })))] {
                let p = OverlayPanel(frame: CGRect(x: 400, y: 300, width: 460, height: 80), level: .statusBar); p.contentView = NSHostingView(rootView: v.padding(16)); p.orderFrontRegardless(); await snapOver(name, p); p.close()
            }
            // Four copies on top of each other stand in for a long page.
            let W = i.width, H = i.height, tall = CGContext(data: nil, width: W, height: H * 5, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for k in 0..<5 { tall.draw(i, in: CGRect(x: 0, y: k * H, width: W, height: H)) }
            annotate(tall.makeImage()!, id: c.id, watermark: true); await snap("tall", windows[key]); windows[key]?.close()
            let pb = CIImage(cgImage: i); var r = Recording(duration: 3, hasMic: false, hasSystemAudio: false); r.keys = [KeyPress("⇧⌘K", at: 0.5), KeyPress("⇧⌘K", at: 0.8)]
            if let o = CIContext().createCGImage(FrameRenderer(r).render(pb, outputTime: 1), from: pb.extent), let d = try? await Self.png(o) { try? d.write(to: dir.appendingPathComponent("keys.png")) }
        }
        do {
            let m = ScrollModel(); m.screens = 2.4
            for lost in [false, true] {
                m.lost = lost
                let p = OverlayPanel(frame: CGRect(x: 400, y: 300, width: 520, height: 84), level: .statusBar), v = ClickThroughHost(rootView: ScrollHUD(m: m)); v.sizingOptions = []; p.contentView = v; p.orderFrontRegardless()
                await snapOver(lost ? "scroll-lost" : "scroll-hud", p); p.close()
            }
        }
        let h = RecordingHUD(hasMic: true, near: CGRect(x: 300, y: 200, width: 700, height: 400)); h.model.level = 0.6; h.model.tool = .arrow; h.model.seconds = 42
        await snapOver("hud", panel()); h.close()
        for (n, mode) in [("overlay-shot", SelectionOverlay.Mode.shot), ("overlay-scroll", .scroll), ("overlay-record", .record)] {
            let t = CACurrentMediaTime(); overlay.show(mode); CATransaction.flush()
            if mode == .record, let l = windows["library"] { overlay.hold(at: CGPoint(x: l.frame.midX, y: l.frame.midY)) }
            print("SNAP overlay shown in \(Int((CACurrentMediaTime() - t) * 1000)) ms")
            let you = camera.flatMap { NSApp.window(withWindowNumber: Int($0.windowID)) }
            await snapOver(n, NSApp.windows.first { $0 is OverlayPanel && $0.isVisible && $0 !== you }, with: you)
            if let c = camera { await c.press(); await snapOver(n + "-full", NSApp.windows.first { $0 is OverlayPanel && $0.isVisible && $0 !== you }, with: you); await c.press() }
            overlay.hide(); print("SNAP camera closed with the bar: \(camera == nil)")
        }
        exit(0)
    }
}
#endif

#if DEBUG
/// GRAB_SNAP=/dir GRAB_PART=keep: closing, renaming, deleting and quitting lose nothing and let nothing out.
extension AppDelegate {
    @MainActor private func checkKeeping() async {
        func wait(_ s: Double = 30, until f: () -> Bool) async -> Bool { let t = CACurrentMediaTime(); while !f(), CACurrentMediaTime() - t < s { try? await Task.sleep(for: .milliseconds(20)) }; return f() }
        func say(_ n: String, _ ok: Bool, _ more: String = "") { print("KEEP \(ok ? "ok  " : "FAIL") \(n) \(more)") }
        func words(_ u: URL) async -> String { guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return "" }; return ((try? await TextScanner.scan(i)) ?? []).map(\.text).joined(separator: " ") }
        func frame(_ u: URL) async -> String { guard let i = try? await AVAssetImageGenerator(asset: AVURLAsset(url: u)).image(at: CMTime(seconds: 1, preferredTimescale: 600)).image else { return "none" }; return ((try? await TextScanner.scan(i)) ?? []).map(\.text).joined(separator: " ") }

        // A picture: blurred and marked, then closed.
        guard let p = library.items.first(where: { $0.kind == .image }) else { print("KEEP no picture"); return }
        let before = await words(library.url(p)); say("the picture can be read", before.contains("@"))
        editPicture(p); _ = await wait { pictures[p.id] != nil }
        guard let m = pictures[p.id] else { return }
        m.privacy = true; m.items = [Annotation(tool: .box, points: [CGPoint(x: 50, y: 50), CGPoint(x: 300, y: 200)])]
        let early = await m.result(); say("copying waits for the blur", early.map { $0.width > 0 && !m.checking } ?? false)
        editPicture(p); say("opening it twice keeps one editor", pictures[p.id] === m)
        windows["image-\(p.id)"]?.close(); say("known as out of date at once", await wait(2) { library.stale.contains(p.id) })
        editPicture(p); let again = await wait { pictures[p.id] != nil }
        say("opens again with its marks and blur", again && pictures[p.id]?.items.count == 1 && pictures[p.id]?.privacy == true)
        windows["image-\(p.id)"]?.close(); _ = await wait { library.stale.isEmpty }
        let after = await words(library.url(library.item(p.id)!)); say("the file in Captures is blurred", !after.isEmpty && !after.contains("@"), "\(before.count) then \(after.count) letters")

        // A video: blurred, then closed without copying.
        guard let v = library.items.first(where: { $0.kind == .video }), var r = library.recording(v.id) else { print("KEEP no video"); return }
        if let s = CGImageSourceCreateWithURL(library.originalURL(p.id) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) {
            // A video of the same page.
            let w = i.width & ~1, h = i.height & ~1, u = library.masterURL(v.id); try? FileManager.default.removeItem(at: u)
            var pb: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb); CIContext().render(CIImage(cgImage: i), to: pb!)
            if let mw = try? MovieWriter(url: u, width: w, height: h, h264: false, fps: 30, systemAudio: false, mic: false), let f = try? CMVideoFormatDescription(imageBuffer: pb!) {
                for k in 0..<240 { if let sb = try? CMSampleBuffer(imageBuffer: pb!, formatDescription: f, sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(k + 30), timescale: 30), decodeTimeStamp: .invalid)) { mw.append(sb, to: .video) }; try? await Task.sleep(for: .milliseconds(4)) }
                r.duration = (try? await mw.finish(at: CMTime(value: 270, timescale: 30))) ?? 0
            }
        }
        r.hasMic = false; r.hasSystemAudio = false; r.words = nil; r.cuts = []; r.deletedWords = []; r.zooms = nil
        r.isPrivate = false; r.masks = nil; r.hasWatermark = false; r.trim = Span(0, r.duration); try? library.save(r)
        try? await export(v.id, r, claim(v.id))
        let was = await frame(library.url(v)); say("the video can be read", was.contains("@"), "\(was.count) letters")
        editVideo(v.id); editors[v.id]?.r.isPrivate = true
        windows["video-\(v.id)"]?.close(); say("known as out of date at once", library.stale.contains(v.id))
        say("made again after closing", await wait { !library.stale.contains(v.id) })
        let hidden = await frame(library.url(library.item(v.id)!)); say("the video in Captures is blurred", hidden != "none" && !hidden.contains("@"), "\(hidden.count) letters")

        // Opened before it was checked.
        r = library.recording(v.id)!; r.masks = nil; try? library.save(r)
        editVideo(v.id); guard let e = editors[v.id] else { return }
        say("stays private while it is checked", e.r.isPrivate); say("checked by itself", await wait { e.r.masks != nil } && e.r.isPrivate)
        // Renamed and changed while it is exported.
        e.r.hasWatermark = true
        let t = Task { await e.export() }; _ = await wait { (e.progress ?? 0) > 0.01 }
        library.rename(v.id, to: "Renamed on the way"); e.r.showClicks.toggle(); e.r.trim = Span(0, 2)
        await t.value
        let d = (try? await AVURLAsset(url: library.url(library.item(v.id)!)).load(.duration).seconds) ?? 0
        say("the last change is in the renamed file", e.copied && abs(d - 2) < 0.2 && !library.stale.contains(v.id), "\(library.item(v.id)!.fileName), \(d) s, \(e.message ?? "no message")")
        say("one file", (try? FileManager.default.contentsOfDirectory(atPath: library.folder.path).filter { $0.hasSuffix("mp4") || $0.hasPrefix(".") && $0 != ".DS_Store" })?.count == 1)

        // Deleted while it is exported.
        e.r.trim = Span(0, 7); let x = Task { await e.export() }; _ = await wait { (e.progress ?? 0) > 0.01 }
        trash(v.id); await x.value; try? await Task.sleep(for: .milliseconds(800))
        say("deleted while exporting stays deleted", (try? FileManager.default.contentsOfDirectory(atPath: library.folder.path).filter { $0.hasSuffix("mp4") })?.isEmpty == true && windows["video-\(v.id)"] == nil)

        // The shortcut comes back when Settings is closed in the middle of changing it.
        showSettings(); settings?.record(); let off = settings?.recording == true; let sm = settings; windows["settings"]?.close(); say("closing Settings ends the change", off && sm?.recording == false && settings == nil)
        // Typing in the write-up keeps its own ⌘Z. (⌘C goes the same way, but would touch your clipboard.)
        do {
            let id = UUID(); var r = Recording(id: id, duration: 2, hasMic: true, hasSystemAudio: false); r.words = [Word(id: 0, text: "hi", start: 0, end: 1)]; r.writeUp = "Steps"
            FileManager.default.createFile(atPath: library.masterURL(id).path, contents: Data()); try? library.save(r); library.add(Capture(id: id, kind: .video, fileName: "w.mp4")); editVideo(id)
            let m = editors[id]!, w = windows["video-\(id)"]!; m.showsWords = true; m.r.showCaptions = true
            func find(_ v: NSView?) -> NSTextView? { v.flatMap { v in v as? NSTextView ?? v.subviews.lazy.compactMap(find).first } }
            _ = await wait(4) { find(w.contentView) != nil }
            if let t = find(w.contentView) {
                w.makeFirstResponder(t); t.insertText("X", replacementRange: NSRange(location: 0, length: 0)); try? await Task.sleep(for: .milliseconds(300)); let typed = m.r.writeUp
                func press(_ c: String, _ f: NSEvent.ModifierFlags) { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 6) { NSApp.postEvent(e, atStart: false) } }
                press("z", .command)
                say("⌘Z undoes typing, not the video", await wait(3) { m.r.writeUp == "Steps" } && typed == "XSteps" && m.r.showCaptions, "typed \(typed ?? ""), now \(m.r.writeUp ?? "")")
                press("Z", [.command, .shift]); say("⇧⌘Z brings it back", await wait(3) { m.r.writeUp == "XSteps" })
            } else { say("write-up field", false) }
            _ = library.trash(id)
        }
        // Cards and what they hold go away.
        weak var card: StripModel?
        do { let i = CGContext(data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
            if let png = try? await Self.png(i) { try? keep(i, png, next(), app: nil) }; card = strip.model; say("a card is small", (card?.thumbnail?.size.width ?? 0) <= 450) }
        strip.hide(); say("a closed card is gone", await wait(4) { card == nil })
        // Quitting with an open editor keeps its marks.
        guard let q = library.items.first(where: { $0.id == p.id }) else { return }
        editPicture(q); _ = await wait { pictures[q.id] != nil }
        pictures[q.id]?.items.append(Annotation(tool: .box, points: [CGPoint(x: 90, y: 90), CGPoint(x: 200, y: 180)])); print("KEEP quitting \(q.id)")
        // From the run loop, as a menu does it.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.1); try? await Task.sleep(for: .seconds(20)); print("KEEP FAIL did not quit")
    }
}
#endif

#if DEBUG
/// GRAB_CHECK=1 takes real captures of a window it opens itself, reads them back, and quits.
extension AppDelegate {
    private struct Page: View {
        var body: some View {
            TimelineView(.animation(minimumInterval: 0.1)) { c in
                VStack(alignment: .leading, spacing: 24) {
                    Text("Capture check page"); Text("Account 88213377")
                    Rectangle().fill(.blue).frame(width: 40, height: 40).offset(x: 300 + 250 * sin(c.date.timeIntervalSinceReferenceDate * 3))
                }.font(.system(size: 34)).foregroundStyle(.black).padding(40).frame(width: 760, height: 420, alignment: .topLeading).background(.white)
            }
        }
    }
    private struct LongPage: View {
        var body: some View {
            VStack(spacing: 0) {
                Text("Sticky title bar").font(.system(size: 20, weight: .bold)).frame(maxWidth: .infinity, minHeight: 50).background(.yellow)
                ScrollView { VStack(alignment: .leading, spacing: 0) { ForEach(0..<110, id: \.self) { Text("Row \(2000 + $0) item \($0 * 7919 % 9973)").font(.system(size: 20)).frame(height: 34) } }.padding(.horizontal, 30).frame(maxWidth: .infinity, alignment: .leading) }
            }.foregroundStyle(.black).frame(width: 760, height: 420).background(.white)
        }
    }
    @MainActor private func checkScrolling(_ w: NSWindow) async {
        w.contentViewController = NSHostingController(rootView: LongPage()); w.setContentSize(CGSize(width: 760, height: 420))
        try? await Task.sleep(for: .milliseconds(700))
        // Well inside the window, so nothing else on the screen is ever in the picture.
        let f = Geometry.flip(w.frame, primaryHeight: Capturer.primaryHeight)
        let window = Target.window(id: CGWindowID(w.windowNumber), frame: f, app: "check"), region = Target.region(CGRect(x: f.minX + 10, y: f.minY + 50, width: f.width - 20, height: f.height - 54).integral, display: w.screen!.displayID)
        func find(_ v: NSView?) -> NSScrollView? { v.flatMap { v in v as? NSScrollView ?? v.subviews.lazy.compactMap(find).first } }
        guard let sv = find(w.contentView), let doc = sv.documentView else { print("CHECK scrolling: no page"); return }
        let end = doc.frame.height - sv.contentView.bounds.height
        for (name, t) in [("window", window), ("area", region)] {
            func go(_ y: CGFloat) { sv.contentView.scroll(to: CGPoint(x: 0, y: max(0, min(end, y)))); sv.reflectScrolledClipView(sv.contentView) }
            go(0); try? await Task.sleep(for: .milliseconds(500))
            let n = library.items.count
            scrollShot(t); let t0 = CACurrentMediaTime(); while scroll == nil, CACurrentMediaTime() - t0 < 12 { try? await Task.sleep(for: .milliseconds(30)) }
            guard scroll != nil else { print("CHECK scrolling \(name) did not start"); continue }
            // About as fast as a brisk two-finger scroll, with a pause and a step back.
            // The area also gets one jump that is too far, and scrolls back when told to.
            var y: CGFloat = 0, k = 0, lost = 0, found = 0
            while y < end, k < 900 {
                k += 1; let was = scroll?.model.lost == true
                y += was ? -40 : name == "area" && k == 90 ? 700 : k == 40 ? -120 : k > 60 && k < 70 ? 0 : 26
                go(y); try? await Task.sleep(for: .milliseconds(16))
                let now = scroll?.model.lost == true; if now, !was { lost += 1 }; if was, !now { found += 1 }
            }
            let pace = scroll?.pace ?? ""
            try? await Task.sleep(for: .milliseconds(200))
            let screens = scroll?.model.screens ?? 0, t1 = CACurrentMediaTime()
            endScroll(true)
            while library.items.count <= n, CACurrentMediaTime() - t1 < 30 { try? await Task.sleep(for: .milliseconds(30)) }
            let took = Int((CACurrentMediaTime() - t1) * 1000)
            guard library.items.count > n, let i = Self.seen, let lines = try? await TextScanner.scan(i) else { print("CHECK scrolling \(name) FAILED"); continue }
            let rows = lines.sorted { $0.rect.minY < $1.rect.minY }.compactMap { l in l.text.range(of: "Row 2,?[0-9]{3}", options: .regularExpression).flatMap { Int(l.text[$0].dropFirst(4).filter(\.isNumber)) } }
            let wanted = Array(2000..<2110), titles = lines.filter { $0.text.contains("Sticky") }.count
            print("CHECK scrolling \(name): \(i.width)x\(i.height), \(String(format: "%.1f", screens)) screens, rows \(rows == wanted ? "all 110 once and in order" : "WRONG: \(rows.count) read, missing \(wanted.filter { !rows.contains($0) }.prefix(5)), repeated \(rows.count - Set(rows).count)"), title bar \(titles) time(s), too fast \(lost), found again \(found), \(pace), ready after \(took) ms, sheet gone \(!NSApp.windows.contains { $0 is OverlayPanel && $0.isVisible && $0.frame.width == 520 })")
            strip.hide()
        }
        // Changing your mind leaves nothing behind.
        let n = library.items.count
        scrollShot(region); let t0 = CACurrentMediaTime(); while scroll == nil, CACurrentMediaTime() - t0 < 12 { try? await Task.sleep(for: .milliseconds(30)) }
        endScroll(false); try? await Task.sleep(for: .milliseconds(500))
        print("CHECK scrolling cancelled: \(library.items.count == n ? "nothing saved" : "SAVED"), ready for the next capture \(!busy)")
    }
    @MainActor func checkCapture() async {
        setvbuf(stdout, nil, _IONBF, 0)
        print("CHECK permission: \(CGPreflightScreenCaptureAccess())")
        guard CGPreflightScreenCaptureAccess() else { exit(1) }
        /// Reports only whether the expected text is there, never what else was read.
        func read(_ i: CGImage) async -> String {
            let t = ((try? await TextScanner.scan(i)) ?? []).map(\.text).joined(separator: " ")
            return "title \(t.contains("Capture check page") ? "readable" : "MISSING"), number \(t.contains("88213377") || t.contains("88213") ? "VISIBLE" : "hidden"), \(t.count) characters, timestamp \(t.contains(Date().formatted(.dateTime.year())) ? "there" : "none")"
        }
        func wait(_ s: Double, until f: () -> Bool) async { let t = CACurrentMediaTime(); while !f(), CACurrentMediaTime() - t < s { try? await Task.sleep(for: .milliseconds(50)) } }
        show("check", "Check", CGSize(width: 760, height: 420), Page(), resizable: false)
        windows["check"]?.level = .floating
        try? await Task.sleep(for: .seconds(1))
        let w = windows["check"]!, f = Geometry.flip(w.frame, primaryHeight: Capturer.primaryHeight)
        let window = Target.window(id: CGWindowID(w.windowNumber), frame: f, app: "check"), region = Target.region(f.insetBy(dx: 6, dy: 40).integral, display: w.screen!.displayID)
        print("CHECK window listed for clicking: \(Capturer.windows().contains { $0.id == CGWindowID(w.windowNumber) })")

        if UserDefaults.standard.string(forKey: "only") == "scrolling" { await checkScrolling(w); exit(0) }
        // Gestures, with the capture itself switched off.
        let real = overlay.onPick, mid = CGPoint(x: w.frame.midX, y: w.frame.midY)
        var got = "nothing"
        overlay.onPick = { t, m in
            switch t {
            case .window(let id, _, _): got = id == CGWindowID(w.windowNumber) ? "the window" : "another window"
            case .region(let r, _): got = r.size == w.screen!.frame.size ? "full screen" : "area \(Int(r.width))x\(Int(r.height))"
            }
        }
        for (name, pts, hold) in [("click", [mid], 0.05), ("hold", [mid], 0.5), ("shaky hold", [mid, CGPoint(x: mid.x + 3, y: mid.y + 2)], 0.5), ("drag", [mid, CGPoint(x: mid.x + 50, y: mid.y + 40), CGPoint(x: mid.x + 200, y: mid.y + 100)], 0.05)] {
            got = "nothing"; overlay.show(.shot); await overlay.play(pts, hold: hold); print("CHECK \(name) takes \(got)")
        }
        overlay.show(.record); try? await Task.sleep(for: .milliseconds(400))
        if let b = overlay.barButtons { print("CHECK bar \(Int(b.width))x\(Int(b.height)): on it \(overlay.hits(CGPoint(x: b.midX + 60, y: b.midY))), just left \(overlay.hits(CGPoint(x: b.minX - 6, y: b.midY))), on the hint \(overlay.hits(CGPoint(x: b.midX, y: b.maxY + 18)))") }
        overlay.hide(); overlay.onPick = real

        // The preview's own gestures. Lifting is stubbed so the real mouse is left alone.
        do {
            func play(_ name: String, secrets: Int = 0, busy: Bool = false, _ moves: [CGPoint], from at: CGPoint? = nil, then: ((ThumbnailView) -> Void)? = nil) async {
                var did: [String] = []
                let m = StripModel(id: UUID(), isVideo: false, title: "Blurring"); m.secrets = secrets; m.progress = busy ? 0.5 : nil
                m.onEdit = { did.append("edit") }; m.onRedact = { did.append("blur") }; m.onTrash = { did.append("trash") }
                strip.show(m); try? await Task.sleep(for: .milliseconds(500))
                guard let v = strip.view, let win = v.window else { print("CHECK preview \(name): no preview"); return }
                v.lift = { _ in did.append("pick up") }
                let s = at ?? CGPoint(x: v.picture.midX, y: v.picture.maxY - 12)
                func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
                if let then { then(v) } else {
                    v.mouseDown(with: e(.leftMouseDown, s))
                    for d in moves { v.mouseDragged(with: e(.leftMouseDragged, CGPoint(x: s.x + d.x, y: s.y + d.y))) }
                    let l = moves.last ?? .zero; v.mouseUp(with: e(.leftMouseUp, CGPoint(x: s.x + l.x, y: s.y + l.y)))
                }
                print("CHECK preview \(name): \(did.isEmpty ? "nothing" : did.joined(separator: ", ")), \(strip.model === m ? "stays" : "gone")"); strip.hide()
            }
            let pill = ThumbnailView(StripModel(id: UUID(), isVideo: false, title: "")).pill
            await play("click", [])
            await play("click on Blur", secrets: 2, [], from: CGPoint(x: pill.midX, y: pill.midY))
            await play("click beside Blur", secrets: 2, [])
            await play("swipe right", [CGPoint(x: 10, y: 0), CGPoint(x: 80, y: 6)])
            await play("small nudge right", [CGPoint(x: 10, y: 0), CGPoint(x: 25, y: 2)])
            await play("drag up", [CGPoint(x: 0, y: 10), CGPoint(x: 0, y: 60)])
            await play("drag down", [CGPoint(x: 2, y: -10), CGPoint(x: 0, y: -60)])
            await play("drag left", [CGPoint(x: -10, y: 0), CGPoint(x: -60, y: 0)])
            await play("right, then down", [CGPoint(x: 10, y: 0), CGPoint(x: 20, y: -40)])
            await play("drag while blurring", busy: true, [CGPoint(x: 0, y: 10), CGPoint(x: 0, y: 60)])
            await play("dropped on Trash", []) { $0.dropped(.delete) }
            await play("dropped in an app", []) { $0.dropped(.copy) }
            await play("dropped nowhere", []) { $0.dropped([]) }
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png"); try? Data([1]).write(to: u)
            let m = StripModel(id: UUID(), isVideo: false, title: ""); var gone = false; m.url = { u }; m.onTrash = { gone = true }
            strip.show(m); strip.view?.dropped(.generic); try? FileManager.default.removeItem(at: u); await wait(4) { gone }
            print("CHECK preview file moved away by someone else: \(gone ? "removed from Captures" : "STILL LISTED")")
        }

        // Three captures as fast as they can be taken, all being blurred.
        do {
            let n = library.items.count, t0 = CACurrentMediaTime()
            for k in 1...3 { await wait(10) { !busy }; shoot(k % 2 == 0 ? window : region); print("CHECK burst: capture \(k) accepted at \(Int((CACurrentMediaTime() - t0) * 1000)) ms") }
            await wait(70) { library.items.count >= n + 3 }
            print("CHECK burst: \(library.items.count - n) of 3 saved after \(Int((CACurrentMediaTime() - t0) * 1000)) ms, clipboard belongs to capture \(copied) of \(started)")
            strip.hide()
        }
        for (name, t) in [("window", window), ("region", region)] {
            let n = library.items.count, t0 = CACurrentMediaTime()
            shoot(t); await wait(70) { library.items.count > n }
            guard library.items.count > n, let i = NSImage(contentsOf: library.url(library.items[0]))?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("CHECK \(name) screenshot FAILED"); continue }
            print("CHECK \(name) screenshot \(i.width)x\(i.height) in \(Int((CACurrentMediaTime() - t0) * 1000)) ms, privacy \(Settings.privacy): \(await read(i))")
            strip.hide()
        }
        // Live before recording: there at once, moves when dragged, fills on a tap and goes back.
        Settings.cameraShape = .circle
        do {
            guard let c = CameraBubble(on: w.screen!) else { print("CHECK no camera preview"); exit(1) }
            let t = CACurrentMediaTime(); c.show(); await c.ready(); let first = Int((CACurrentMediaTime() - t) * 1000)
            let a = c.frame; await c.press(moving: CGSize(width: 120, height: 90)); let b = c.frame
            await c.press(); let full = c.frame; await c.press(); let back = c.frame
            print("CHECK camera preview: picture after \(first) ms, dragged by \(Int(b.minX - a.minX)),\(Int(b.minY - a.minY)); tap \(Int(b.width))x\(Int(b.height)) to \(Int(full.width))x\(Int(full.height)); tap again back in place \(back == b)")
            c.close()
        }
        // The camera picture, with stripes standing in for the camera: it must be in the video,
        // sharp although Blur is on, in the chosen shape, while the number stays hidden.
        for (name, t, shape) in [("circle over an area", region, CameraBubble.Shape.circle), ("rectangle over a window", window, .rectangle), ("full size over an area", region, .full)] {
            let n = library.items.count
            Settings.cameraShape = shape
            record(t, camera: true); await wait(16) { session != nil }
            guard let s = session else { print("CHECK camera \(name): recording did not start"); continue }
            try? await Task.sleep(for: .seconds(2.5))
            let size = ((try? FileManager.default.attributesOfItem(atPath: s.url.path)[.size] as? Int) ?? 0) / 1024
            await finishRecording()
            guard library.items.count > n, let c = library.items.first, let r = library.recording(c.id), let spot = r.camera?.first else { print("CHECK camera \(name) FAILED"); continue }
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: library.url(c))); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
            guard let f = try? await g.image(at: CMTime(seconds: 1.5, preferredTimescale: 600)).image else { continue }
            let b = NSBitmapImageRep(cgImage: f), W = CGFloat(f.width), H = CGFloat(f.height), q = CGRect(x: spot.rect.minX * W, y: spot.rect.minY * H, width: spot.rect.width * W, height: spot.rect.height * H)
            func red(_ x: CGFloat, _ y: CGFloat) -> CGFloat { b.colorAt(x: Int(x), y: Int(y))?.usingColorSpace(.sRGB)?.redComponent ?? -1 }
            let line = (0..<80).map { red(q.midX - 40 + CGFloat($0), q.midY) }, contrast = line.max()! - line.min()!
            let corner = (0..<12).map { red(q.minX + 14 + CGFloat($0), q.minY + 14) }, filled = corner.max()! - corner.min()! > 0.2 || corner.min()! < 0.8
            print("CHECK camera \(name): in the video \(contrast > 0.5 ? "and sharp (\(String(format: "%.2f", contrast)))" : "NO, contrast \(contrast)"), about \(size) KB, \(Int(q.width))x\(Int(q.height)) px, corner \(filled ? "filled" : "empty"), window gone \(s.camera == nil), \(await read(f))")
            strip.hide()
        }
        do {
            Settings.cameraShape = .circle
            let n = library.items.count
            record(region, camera: true); await wait(16) { session != nil }
            if let s = session {
                try? await Task.sleep(for: .seconds(1)); await s.camera?.press(); try? await Task.sleep(for: .seconds(1)); await s.camera?.press(); try? await Task.sleep(for: .seconds(1))
                await finishRecording()
                if library.items.count > n, let c = library.items.first, let r = library.recording(c.id) {
                    let g = AVAssetImageGenerator(asset: AVURLAsset(url: library.url(c))); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
                    var seen: [String] = []
                    for t in [0.6, 2.1, r.duration - 0.4] {
                        guard let f = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { continue }
                        // The page is white near its top right corner, so anything else there is the camera at full size.
                        let b = NSBitmapImageRep(cgImage: f), row = (0..<80).map { b.colorAt(x: f.width - 100 + $0, y: 60)?.usingColorSpace(.sRGB)?.blueComponent ?? 0 }
                        seen.append(row.min()! < 0.8 ? "full" : "small")
                    }
                    let faces = (r.masks ?? []).filter { $0.rect.width > 0.3 }.count
                    print("CHECK tapping while recording: \(seen.joined(separator: ", ")); large blurs over the camera \(faces)")
                }
            }
            strip.hide(); Settings.cameraShape = .circle
        }
        for (name, t) in [("window", window), ("region", region)] {
            let n = library.items.count
            let r0 = CACurrentMediaTime()
            record(t); await wait(16) { session != nil }
            guard let s = session else { print("CHECK \(name) recording did not start"); continue }
            print("CHECK \(name) recording running after \(Int((CACurrentMediaTime() - r0) * 1000)) ms")
            s.pick(.box); await s.canvas?.view.play(.box, from: CGPoint(x: 0.55, y: 0.1), to: CGPoint(x: 0.75, y: 0.35))
            s.pick(.text); await s.canvas?.view.play(.text, from: CGPoint(x: 0.6, y: 0.7), to: .zero, text: "Look here")
            s.pick(.arrow); await s.canvas?.view.play(.arrow, from: CGPoint(x: 0.9, y: 0.9), to: CGPoint(x: 0.8, y: 0.5))
            s.pressed("⇧⌘K"); try? await Task.sleep(for: .milliseconds(80)); print("CHECK \(name) recording: shortcut shown live \(s.keyPanel?.visible == true)")
            print("CHECK \(name) recording: frame on screen \(s.outline?.window.isVisible == true), lets clicks through \(s.outline?.window.ignoresMouseEvents == true)")
            try? await Task.sleep(for: .seconds(4))
            let t0 = CACurrentMediaTime()
            await finishRecording()
            guard library.items.count > n, let c = library.items.first, let r = library.recording(c.id) else { print("CHECK \(name) recording FAILED"); continue }
            let u = library.url(c), g = AVAssetImageGenerator(asset: AVURLAsset(url: u)), bytes = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
            let frame = try? await g.image(at: CMTime(seconds: 2, preferredTimescale: 600)).image
            print("CHECK \(name) recording \(String(format: "%.1f", r.duration)) s, \(frame?.width ?? 0)x\(frame?.height ?? 0), \(bytes / 1024) KB, sound \(r.hasSystemAudio), masks \(r.masks?.count ?? -1), live previews \(s.previews) (up to \(s.previewed) hidden), ready \(Int((CACurrentMediaTime() - t0) * 1000)) ms after stop")
            if let k = r.keys?.first {
                // The live one must not be recorded, or it would be in the video twice.
                func lit(_ u: URL) async -> Bool {
                    let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
                    guard let i = try? await g.image(at: CMTime(seconds: k.time + 0.5, preferredTimescale: 600)).image, let (_, b) = KeyPress.picture(k.text, size: CGSize(width: i.width, height: i.height)), let c = i.cropping(to: b.insetBy(dx: 8, dy: 8)) else { return false }
                    // The page is white there, and the caps are dark.
                    var o: UInt8 = 0; let x = CGContext(data: &o, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!; x.interpolationQuality = .medium; x.draw(c, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    return o < 200
                }
                print("CHECK \(name) recording: shortcut in the finished video \(await lit(library.url(c))), in the raw one \(await lit(library.masterURL(r.id)))")
            }
            print("CHECK \(name) recording: shortcuts \((r.keys ?? []).map(\.text)), voice cleaned \(r.hasCleanVoice)")
            print("CHECK \(name) recording: drawn \(r.strokes.map { $0.kind.rawValue }.joined(separator: ", "))")
            if let frame {
                let b = NSBitmapImageRep(cgImage: frame), side = b.colorAt(x: Int(0.55 * Double(frame.width)), y: Int(0.22 * Double(frame.height)))?.usingColorSpace(.sRGB)
                print("CHECK   box in the video: \((side?.redComponent ?? 0) > 0.8 && (side?.greenComponent ?? 1) < 0.5)")
                print("CHECK   reads: \(await read(frame))")
                // The page is white right up to the area's edges, so any frame or dimming would show here.
                if name == "region" {
                    let x = frame.width - 1, y = frame.height - 1
                    let low = [(0, 0), (x, 0), (0, y), (x, y), (x / 2, 0), (x / 2, y), (0, y / 2), (x, y / 2)].compactMap { b.colorAt(x: $0.0, y: $0.1)?.usingColorSpace(.sRGB) }.map { min($0.redComponent, $0.greenComponent, $0.blueComponent) }.min() ?? 0
                    print("CHECK   edges of the video: \(low > 0.95 ? "clean" : "MARKED \(low)"); frame gone after stop: \(s.outline == nil)")
                }
            }
            strip.hide()
        }
        do {
            func n(_ c: Int, _ f: CGEventFlags) -> String { KeyWatcher.name(code: c, f) ?? "nothing" }
            print("CHECK keys: ⌘K \(n(kVK_ANSI_K, .maskCommand)), ⇧⌘P \(n(kVK_ANSI_P, [.maskCommand, .maskShift])), ⌥← \(n(kVK_LeftArrow, .maskAlternate)), Esc \(n(kVK_Escape, [])); typing a \(n(kVK_ANSI_A, [])), A \(n(kVK_ANSI_A, .maskShift)), 7 \(n(kVK_ANSI_7, [])), ⌥E \(n(kVK_ANSI_E, .maskAlternate)), Return \(n(kVK_Return, [])), own shortcut \(n(Settings.keyCode, [.maskCommand, .maskShift]))")
        }
        await checkScrolling(w)
        exit(0)
    }
}
#endif
