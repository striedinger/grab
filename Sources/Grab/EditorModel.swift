import AVKit
import GrabCore
import SwiftUI
import Translation

// Used by the Mac and the iPhone app.

/// Where the video is now, on its own so that playing doesn't redraw the whole editor.
final class Playhead: ObservableObject { @Published var time = 0.0 }

/// Something on the timeline that can be picked, moved and made longer.
enum Pick: Equatable { case zoom(UUID), mark(UUID) }

extension Pick { var isZoom: Bool { if case .zoom = self { true } else { false } } }

/// The video editor without its looks.
final class EditorModel: ObservableObject {
    @Published var r: Recording { didSet { if r != oldValue { changed(old: oldValue) } } }
    @Published var progress: Double?
    @Published var message: String?
    @Published var transcribing: String?
    let player = AVPlayer(), master: URL
    /// Also says whether the video looks different now.
    var onSave: (Recording, Bool) -> Void = { _, _ in }
    var onScan: (@escaping (Double) -> Void) async throws -> [Privacy.Mask] = { _ in [] }
    @Published private(set) var scanProgress: Double?
    @Published private(set) var cleaning = false
    private var hasVoice: Bool { FileManager.default.fileExists(atPath: VoiceCleaner.url(for: master).path) }
    var onExport: (Recording, @escaping (Double) -> Void) async throws -> Void = { _, _ in }
    /// The file is there and has everything in it.
    var onDone: () -> Void = {}
    private var building: Task<Void, Never>?
    @Published private(set) var copied = false
    @Published private(set) var playing = false
    /// Source time, matching the timeline.
    let head = Playhead()
    private var playhead: Double { get { head.time } set { head.time = newValue } }
    /// What is picked on the timeline.
    @Published var pick: Pick? { didSet { if pick != oldValue { focusChanged() } } }
    /// Pictures along the timeline, and the shape of the video.
    @Published private(set) var film: [CGImage] = []
    @Published private(set) var shape = 1.6
    private var filming: Task<Void, Never>?, loaded: (asset: AVAsset, map: TimeMap, clean: Bool)?, refreshing = false, held: Recording?
    private var clock: Any?, rate: NSKeyValueObservation?
    private var history: [Recording] = [], undoing = false
    var canUndo: Bool { !history.isEmpty }
    private var anchor: Int?
    /// Drawing on the paused picture; nil when the mouse does nothing there.
    @Published private(set) var tool: Stroke.Kind?
    func use(_ k: Stroke.Kind?) { tool = k; if k != nil { pick = nil; player.pause() } }
    /// New marks show for three seconds from where the video is paused.
    func draw(_ s: Stroke) {
        let t = playhead, v = r.viewport(at: t)
        var n = s
        n.points = s.points.map { CGPoint(x: v.minX + $0.x * v.width, y: v.minY + $0.y * v.height) }
        n.times = s.points.map { _ in max(0, t - 0.05) }; n.until = t + 3
        var next = r; next.strokes.append(n); next.showStrokes = true; r = next
        pick = .mark(n.id)
    }
    func watermarkChanged() { if r.hasWatermark || r.hasStamp { copied = false; marks += 1; onSave(r, true); refresh() } }
    private var marks = 0

    /// Which half of the options is open.
    @Published var showsWords = false
    #if os(macOS)
    private var keys: Any?
    /// Space, arrows, Delete and Esc, except while typing, when they belong to the text.
    func watchKeys(_ on: Bool) {
        if let k = keys { NSEvent.removeMonitor(k); keys = nil }
        guard on else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let w = e.window, w.identifier?.rawValue == "video-\(r.id)" else { return e }
            // The Copy and Undo buttons would take these from the text being typed.
            if let t = w.firstResponder as? NSText, Self.typing(e, in: t) { return nil }
            guard !(w.firstResponder is NSText), e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return e }
            return key(e.keyCode) ? nil : e
        }
    }
    static func typing(_ e: NSEvent, in t: NSText) -> Bool {
        let held = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (e.charactersIgnoringModifiers?.lowercased(), held) {
        case ("c", .command): t.copy(nil); return true
        case ("z", .command): t.undoManager?.undo()
        case ("z", [.command, .shift]): t.undoManager?.redo()
        default: return false
        }
        (t as? NSTextView)?.didChangeText()   // undoing doesn't say so itself, and the text would be kept as it was
        return true
    }
    func key(_ code: UInt16) -> Bool {
        switch code {
        case 49: togglePlay()
        case 123: step(-1)
        case 124: step(1)
        case 51, 117: guard tool == nil, let p = pick else { return false }; delete(p)
        case 53: guard tool == nil, pick != nil else { return false }; pick = nil
        default: return false
        }
        return true
    }
    #endif

    // MARK: Zooms and marks

    /// The picked zoom, while its frame is shown over the paused picture.
    var focus: FocusZoom? { guard case .zoom(let id) = pick, !playing, tool == nil else { return nil }; return r.zooms?.first { $0.id == id } }
    /// The preview shows the whole picture while choosing what to zoom to.
    private var preview: Recording { var p = r; if focus != nil { p.zooms = nil }; return p }
    private func focusChanged() { refresh() }
    /// Three seconds from here, at the pointer as it was then.
    func addZoom() {
        tool = nil; player.pause()
        let t = playhead
        if let z = r.zooms?.first(where: { t >= $0.start - 0.01 && t < $0.end - 0.2 }) { select(.zoom(z.id)); return }
        let next = (r.zooms ?? []).map(\.start).filter { $0 > t }.min() ?? r.duration, end = min(t + 3, next, r.duration)
        let start = max(0, end - t < FocusZoom.shortest ? end - 2 : t)
        let z = FocusZoom(start: start, end: max(end, min(r.duration, start + FocusZoom.shortest)), point: r.cursor.last { $0.time <= t }?.point ?? CGPoint(x: 0.5, y: 0.5))
        r.zooms = ((r.zooms ?? []) + [z]).sorted { $0.start < $1.start }
        select(.zoom(z.id))
    }
    var zoomsToClicks: Bool {
        get { r.zooms?.contains { $0.clicks != nil } ?? false }
        set {
            let own = (r.zooms ?? []).filter { $0.clicks == nil }
            // Never on top of one that was placed by hand.
            let new = newValue ? FocusZoom.following(r.clicks, duration: r.duration).filter { z in !own.contains { $0.start < z.end && $0.end > z.start } } : []
            r.zooms = (own + new).sorted { $0.start < $1.start }
            if case .zoom(let id) = pick, r.zooms?.contains(where: { $0.id == id }) != true { pick = nil }
        }
    }
    private func span(_ p: Pick) -> Span? {
        switch p {
        case .zoom(let id): r.zooms?.first { $0.id == id }.map { Span($0.start, $0.end) }
        case .mark(let id): r.strokes.first { $0.id == id }.map { Span($0.start, $0.end) }
        }
    }
    func select(_ p: Pick) {
        tool = nil; player.pause(); pick = p
        // Go to where it can be seen.
        if let s = span(p), playhead < s.start + 0.02 || playhead > s.end - 0.02 { seek(source: min(s.start + (p.isZoom ? 0.6 : 0.8), (s.start + s.end) / 2)) }
    }
    func place(_ p: Pick, from a: Double, to b: Double) {
        switch p {
        case .zoom(let id): guard let i = r.zooms?.firstIndex(where: { $0.id == id }), var z = r.zooms?[i] else { return }
            if abs((b - a) - (z.end - z.start)) < 0.001 { z = z.moved(to: a) } else { z.start = a; z.end = b }
            r.zooms?[i] = z
        case .mark(let id): guard let i = r.strokes.firstIndex(where: { $0.id == id }) else { return }
            var s = r.strokes[i]
            if abs((b - a) - (s.end - s.start)) < 0.001 { s = s.moved(by: a - s.start) } else { s.until = max(b - Stroke.fade, s.start + 0.1) }
            r.strokes[i] = s
        }
    }
    func delete(_ p: Pick) {
        if pick == p { pick = nil }
        switch p { case .zoom(let id): r.zooms?.removeAll { $0.id == id }; case .mark(let id): r.strokes.removeAll { $0.id == id } }
    }
    func change(_ z: FocusZoom) { if let i = r.zooms?.firstIndex(where: { $0.id == z.id }) { r.zooms?[i] = z } }
    /// Everything between these two counts as one change to undo, such as while a slider moves.
    func hold(_ on: Bool) {
        if on { held = r } else if let h = held { held = nil; if h != r { remember(h) } }
    }
    private func remember(_ old: Recording) { history.append(old); if history.count > 100 { history.removeFirst() } }

    // MARK: Moving through it

    private var wasPlaying: Bool?, seeking = false, wanted: Double?
    /// Follows the mouse; only ever one seek at a time, so it never lags behind.
    func scrub(_ t: Double) {
        if wasPlaying == nil { wasPlaying = player.rate > 0; player.pause() }
        let t = min(max(t, 0), r.duration); playhead = t; wanted = t; nextSeek()
    }
    func scrubbed() { if wasPlaying == true { player.play() }; wasPlaying = nil }
    private func nextSeek() {
        guard !seeking, let t = wanted else { return }
        wanted = nil
        let o = Self.place(t, r.timeMap)
        seeking = true
        player.seek(to: CMTime(seconds: o, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in DispatchQueue.main.async { self?.seeking = false; self?.nextSeek() } }
    }
    /// Where a moment is in the finished video. Inside a removed part that is where playback resumes, and past the end it is the last frame.
    private static func place(_ t: Double, _ m: TimeMap) -> Double {
        m.output(at: t) ?? m.kept.first { $0.start >= t }.flatMap { m.output(at: $0.start) } ?? max(0, m.outputDuration - 1 / Double(Settings.fps))
    }
    func step(_ n: Int) { player.pause(); seek(source: min(max(playhead + Double(n) / Double(Settings.fps), 0), r.duration)) }

    init(_ r: Recording, master: URL) {
        var r = r
        // What used to be one switch is now zooms that can each be changed.
        if r.autoZoom { r.autoZoom = false; r.zooms = (r.zooms ?? []) + FocusZoom.following(r.clicks, duration: r.duration) }
        self.r = r; self.master = master; mustHide = r.isPrivate
        filming = Task { @MainActor [weak self] in
            let a = AVURLAsset(url: master)
            guard let z = try? await a.loadTracks(withMediaType: .video).first?.load(.naturalSize), z.height > 0 else { return }
            self?.shape = z.width / z.height
            let g = AVAssetImageGenerator(asset: a); g.maximumSize = CGSize(width: 240, height: 120)
            let n = max(5, min(18, Int((800 / (54 * z.width / z.height)).rounded()))), step = r.duration / Double(n)
            g.requestedTimeToleranceBefore = CMTime(seconds: step, preferredTimescale: 600); g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
            var all: [CGImage] = []
            for await i in g.images(for: (0..<n).map { CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 600) }) { if let c = try? i.image { all.append(c) }; if Task.isCancelled { return } }
            self?.film = all
        }
        rebuild(keepingTime: 0)
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            guard let self, t.seconds.isFinite else { return }
            if wasPlaying == nil, !seeking { playhead = (self.loaded?.map ?? self.r.timeMap).source(at: t.seconds) }
        }
        rate = player.observe(\.rate) { [weak self] p, _ in DispatchQueue.main.async { guard let self, self.playing != (p.rate > 0) else { return }; self.playing = p.rate > 0; if case .zoom = self.pick { self.refresh() } } }
    }
    deinit { filming?.cancel(); if let c = clock { player.removeTimeObserver(c) } }
    func togglePlay() {
        tool = nil
        if player.rate > 0 { player.pause(); return }
        if player.currentTime().seconds >= r.timeMap.outputDuration - 0.05 { player.seek(to: .zero) }
        player.play()
    }

    /// Recorded with blur on, so it stays on even if checking fails.
    private let mustHide: Bool
    /// Call once it is set up: a recording opened before it was checked waits for that, and is never let out without.
    func begin() { if r.isPrivate, r.masks == nil { Task { @MainActor in _ = await self.check() } } }

    private func changed(old: Recording) {
        let same = old.looksLike(r)
        if !undoing, held == nil, old.words == r.words, old.masks == r.masks, old.translations == r.translations, old.writeUp == r.writeUp { remember(old) }
        onSave(r, !same)
        if old.writeUp != r.writeUp { return }   // not part of the video
        if !same { copied = false }
        if r.captionLanguage != nil, r.showCaptions { translateCaptions() } else { translating = false }
        if r.isPrivate, r.masks == nil { Task { @MainActor in _ = await self.check() } }
        if r.hasCleanVoice, !hasVoice { Task { @MainActor in _ = await self.cleanVoice() } }
        // Most changes only affect what is drawn, and show at once.
        if let l = loaded, l.map == r.timeMap, l.clean == (r.hasCleanVoice && hasVoice) { refresh() } else { rebuild(keepingTime: old.timeMap.source(at: player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0)) }
    }
    /// Draws the same video with its new look; at most once per frame.
    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self else { return }
            refreshing = false
            guard let l = loaded, let i = player.currentItem, i.asset === l.asset else { return }
            i.videoComposition = Exporter.layers(on: l.asset, recording: preview, fps: Settings.fps, mark: Settings.mark, stamp: Settings.stamp())
            message = nil
        }
    }
    /// Made once, next to the recording; later toggles are instant.
    @MainActor private func cleanVoice() async -> Bool {
        while cleaning { try? await Task.sleep(for: .milliseconds(100)) }
        if hasVoice { return true }
        cleaning = true; defer { cleaning = false }
        do { try await VoiceCleaner.clean(master: master, duration: r.duration, to: VoiceCleaner.url(for: master)); rebuild(keepingTime: playhead); return true }
        catch { r.hasCleanVoice = false; message = "Couldn't clean up the voice: \(error.localizedDescription)"; return false }
    }
    /// Finds private info once; later toggles are instant.
    @MainActor private func check() async -> Bool {
        if r.masks != nil { return true }
        while scanProgress != nil { try? await Task.sleep(for: .milliseconds(100)) }
        if r.masks != nil { return true }
        scanProgress = 0; defer { scanProgress = nil }
        do {
            r.masks = try await onScan { p in DispatchQueue.main.async { [weak self] in if self?.scanProgress != nil { self?.scanProgress = p } } }
            return true
        } catch is CancellationError { return false } catch {
            let why = error.localizedDescription
            if mustHide { tell("Couldn't check for private info, so it can't be copied yet. Turn Blur off and on to try again. \(why)") } else { r.isPrivate = false; tell("Couldn't check for private info: \(why)") }
            return false
        }
    }
    // MARK: Words

    @Published private(set) var translating = false
    @Published private(set) var request: TranslationSession.Configuration?
    var captionLanguage: String? {
        get { r.captionLanguage }
        set { var n = r; n.captionLanguage = newValue; n.translations = nil; r = n }
    }
    /// Only the captions that don't have one yet, such as after cutting a word.
    private var untranslated: [String] { let t = r.translations ?? [:]; return Array(Set(r.spokenCaptions.map(\.text).filter { t[$0] == nil })) }
    private func translateCaptions() {
        guard let l = r.captionLanguage, !untranslated.isEmpty else { translating = false; return }
        let to = Locale.Language(identifier: l), from = Translator.language(of: r.spokenCaptions.map(\.text))
        if let from, from.languageCode == to.languageCode, from.script == to.script { r.captionLanguage = nil; tell("This is already in \(Translator.name(to))"); return }
        translating = true
        let next = TranslationSession.Configuration(source: from, target: to)
        if request == next { request?.invalidate() } else { request = next }
    }
    @MainActor func translate(with s: TranslationSession) async {
        guard let l = r.captionLanguage else { return }
        let ask = untranslated
        do {
            let t = try await Translator.translate(ask, with: s)
            guard r.captionLanguage == l else { return }
            translating = false
            var all = r.translations ?? [:]; for (a, b) in zip(ask, t) { all[a] = b }
            r.translations = all
        } catch { if r.captionLanguage == l, !Task.isCancelled { log.error("translation: \(error)"); translating = false; r.captionLanguage = nil; tell(TranslationTrouble.words(error, to: l)) } }
    }
    /// After the change that caused it has settled, which clears messages.
    private func tell(_ s: String) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.message = s } }

    @Published private(set) var writing = false
    @Published private(set) var writeUpCopied = false
    func writeUp(_ k: WriteUp.Kind) {
        guard !writing else { return }
        writing = true; writeUpCopied = false
        let said = r.narration
        Task { @MainActor in
            do { r.writeUp = try await WriteUp.make(k, from: said) } catch { tell(error.localizedDescription) }
            writing = false
        }
    }
    func copyWriteUp() { guard let t = r.writeUp else { return }; Clipboard.copy(text: t); writeUpCopied = true }

    func undo() { guard var h = history.popLast() else { return }; undoing = true; h.words = r.words; h.masks = r.masks; h.writeUp = r.writeUp; if h.captionLanguage == r.captionLanguage { h.translations = r.translations }; r = h; undoing = false }

    private func rebuild(keepingTime t: Double) {
        building?.cancel()
        let r = r, master = master
        building = Task { @MainActor [weak self] in
            if self?.loaded != nil { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            do {
                let a = try await Exporter.assemble(master: master, recording: r, fps: Settings.fps, mark: Settings.mark, stamp: Settings.stamp())
                guard !Task.isCancelled, let self else { return }
                let item = AVPlayerItem(asset: a.asset)
                loaded = (a.asset, r.timeMap, r.hasCleanVoice && hasVoice)
                item.audioMix = a.audioMix; item.videoComposition = focus == nil ? a.video : Exporter.layers(on: a.asset, recording: preview, fps: Settings.fps, mark: Settings.mark, stamp: Settings.stamp())
                let playing = player.rate > 0
                player.replaceCurrentItem(with: item)
                let at = Self.place(t, r.timeMap)
                await player.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                if playing { player.play() }
                message = nil
            } catch is CancellationError {} catch { self?.message = error.localizedDescription }
        }
    }
    func seek(source: Double) {
        player.seek(to: CMTime(seconds: Self.place(source, r.timeMap), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func tap(_ w: Word) {
        let words = r.words ?? []
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        if flags.contains(.option) { seek(source: w.start); return }
        guard let i = words.firstIndex(where: { $0.id == w.id }) else { return }
        if flags.contains(.shift), let a = anchor, let j = words.firstIndex(where: { $0.id == a }) {
            let ids = words[min(i, j)...max(i, j)].map(\.id)
            if r.deletedWords.contains(a) { r.deletedWords.formUnion(ids) } else { r.deletedWords.subtract(ids) }
            return
        }
        #endif
        guard words.contains(where: { $0.id == w.id }) else { return }
        anchor = w.id
        r.deletedWords.formSymmetricDifference([w.id])
    }
    @MainActor func export() async {
        guard progress == nil else { return }
        message = nil
        defer { progress = nil }
        do {
            while true {
                if r.isPrivate { guard await check() else { return } }
                if r.hasCleanVoice, !hasVoice { guard await cleanVoice() else { return } }
                while translating { try await Task.sleep(for: .milliseconds(50)) }
                progress = 0
                let made = r, look = marks
                try await onExport(made) { p in DispatchQueue.main.async { [weak self] in if self?.progress != nil { self?.progress = p } } }
                // Changed while it was being made, such as blur turned on: that one doesn't count.
                guard made.looksLike(r), look == marks else { continue }
                onDone(); copied = true; return
            }
        } catch is CancellationError {} catch { message = error.localizedDescription }
    }
}

struct FlowLayout: Layout {
    func place(_ s: Subviews, _ width: CGFloat, _ f: (Int, CGPoint) -> Void = { _, _ in }) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for i in s.indices {
            let z = s[i].sizeThatFits(.unspecified)
            if x > 0, x + z.width > width { x = 0; y += line + 2; line = 0 }
            f(i, CGPoint(x: x, y: y)); x += z.width; line = max(line, z.height)
        }
        return y + line
    }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { let w = p.width ?? 260; return CGSize(width: w, height: place(subviews, w)) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = place(subviews, b.width) { subviews[$0].place(at: CGPoint(x: b.minX + $1.x, y: b.minY + $1.y), proposal: .unspecified) }
    }
}
