import AppKit
import AVFoundation
import Combine
import ScreenCaptureKit
import GrabCore

/// One recording from start to stop. Video stays clean: highlights, clicks and the
/// cursor path are logged beside it.
final class RecordingSession: NSObject, SCStreamOutput, SCStreamDelegate {
    let id: UUID, target: Target, url: URL
    private let micOn: Bool
    var onLevel: (Float) -> Void = { _ in }
    var onFailure: (Error) -> Void = { _ in }

    private let queue = DispatchQueue(label: "recording", qos: .userInteractive)
    private var stream: SCStream?, writer: MovieWriter?
    private var muted = false, lastLevel = 0.0
    private let systemAudio: Bool
    let privacy: Bool
    private let live: LiveCheck?
    private var voice: VoiceCleaner?   // set before anything is captured
    private var keys: [(String, Double)] = []
    let preview = KeyPreview()
    /// The watermark and timestamp this recording started with.
    let dressing = MovieWriter.Dressing(mark: Settings.watermark ? Settings.mark : nil, stamp: Settings.stamped ? Settings.stamp() : nil)
    /// The finished picture, when it could be made on the way.
    private(set) var finished: URL?
    private var shown: ([Stroke], Int) = ([], 0)
    private(set) var keyPanel: KeyPanel?, previewing: Any?

    #if DEBUG
    var previews = 0, previewed = 0
    #endif
    // Main thread
    private var frame: CGRect
    private var timer: Timer?, clickMonitors: [Any] = []
    private(set) var canvas: DrawingCanvas?
    private(set) var camera: CameraBubble?
    private var spots: [(rect: CGRect, corner: Double, host: Double)] = []
    private(set) var outline: RecordingFrame?
    private var strokes: [Stroke] = []   // host times
    private var clicks: [(CGPoint, Double)] = [], cursor: [(CGPoint, Double)] = []
    private var starting: Task<Void, Error>?, startError: Error?, hasFrame = false
    private var watched = false
    private var optionSince: Double?, tick = 0
    /// Picked from the controls; holding Option draws a quick arrow without it.
    private(set) var tool: Stroke.Kind?
    var onToolDone: () -> Void = {}
    func pick(_ k: Stroke.Kind?) { tool = k; canvas?.pick(k) }

    init(id: UUID, target: Target, url: URL, mic: Bool, systemAudio: Bool, camera: CameraBubble?, privacy: Bool) {
        self.id = id; self.target = target; self.url = url
        self.privacy = privacy; live = privacy ? LiveCheck() : nil
        micOn = mic; self.systemAudio = systemAudio
        frame = target.frame
        super.init()
        self.camera = camera
    }

    @MainActor func start() async throws {
        var target = target
        // A window filter can't include the camera bubble, so record the area the window covers.
        if camera != nil, case .window(_, let f, _) = target {
            let center = CGPoint(x: f.midX, y: f.midY)
            let s = NSScreen.screens.first { Geometry.flip($0.frame, primaryHeight: Capturer.primaryHeight).contains(center) } ?? NSScreen.screens[0]
            target = .region(f.intersection(Geometry.flip(s.frame, primaryHeight: Capturer.primaryHeight)), display: s.displayID)
            frame = target.frame
        }
        log.info("recording: preparing")
        if case .region(let r, let d) = target { outline = RecordingFrame(around: r, display: d) }
        camera?.begin(in: frame); camera?.show()
        await camera?.ready()
        followCamera()
        let canvas = DrawingCanvas()
        canvas.onStroke = { [weak self] in self?.strokes.append($0) }
        canvas.view.onUndo = { [weak self] in self?.queue.async { self?.writer?.dropFinished() } }
        canvas.onDone = { [weak self] in self?.onToolDone() }
        canvas.place(over: frame)
        self.canvas = canvas
        let small = CIContext(options: [.cacheIntermediates: false])
        live?.onPreview = { [weak self] rects, b in
            // Frames may keep coming for a moment after the recording ended.
            let i = rects.isEmpty ? nil : CoverImage.make(b, small)
            DispatchQueue.main.async {
                // A full-size camera has nothing private under it.
                self?.canvas?.showHidden(self?.camera?.shape == .full ? [] : rects, i)
                #if DEBUG
                if let self { self.previews += 1; self.previewed = max(self.previewed, rects.count) }
                #endif
            }
        }

        let (filter, c) = try await Capturer.filter(for: target, alsoShow: camera.map { [$0.windowID] } ?? [])
        log.info("recording: filter ready")
        let k = min(1, 4096 / CGFloat(max(c.width, c.height)))
        c.width = Int(CGFloat(c.width) * k) & ~1; c.height = Int(CGFloat(c.height) * k) & ~1
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Settings.fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.queueDepth = 8
        c.showsCursor = true
        c.capturesAudio = systemAudio; c.excludesCurrentProcessAudio = true
        c.sampleRate = 48_000; c.channelCount = 2
        c.captureMicrophone = micOn
        if micOn, Settings.cleanVoice { voice = try? VoiceCleaner() }
        let writer = try MovieWriter(url: url, width: c.width, height: c.height, h264: Settings.h264, fps: Settings.fps, systemAudio: systemAudio, mic: micOn, camera: camera != nil, dressing: dressing)
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if systemAudio { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            if micOn { try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
            queue.sync { self.writer = writer }
            log.info("recording: starting stream")
            // macOS can take seconds to confirm the start although frames flow at once, so
            // the first frame is what counts.
            let starting = Task { @MainActor in
                do { try await s.startCapture() } catch { self.startError = error; throw error }
            }
            self.starting = starting
            let deadline = CACurrentMediaTime() + 15
            while !hasFrame {
                if let e = startError { throw e }
                if CACurrentMediaTime() > deadline { throw MovieError("macOS didn't start the recording. Please try again.") }
                try await Task.sleep(for: .milliseconds(10))
            }
            log.info("recording: first frame")
        } catch { stream = s; throw error }   // the caller cancels, which cleans up
        stream = s
        track()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let writer else { return }
        switch type {
        case .screen:
            let a = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
            guard (a?[.status] as? Int) == SCFrameStatus.complete.rawValue else { return }
            let first = writer.origin == nil
            writer.append(sb, to: .video)
            if first { DispatchQueue.main.async { self.hasFrame = true } }
            if let live, writer.origin != nil, let b = sb.imageBuffer { live.add(b, at: sb.presentationTimeStamp.seconds) }
        case .audio: writer.append(sb, to: .system)
        case .microphone:
            if muted { Audio.silence(sb) }
            writer.append(sb, to: .mic)
            if let v = voice, let o = writer.origin, sb.presentationTimeStamp >= o {
                if let s = Audio.mono(sb) { v.add(s, at: (sb.presentationTimeStamp - o).seconds) } else { voice = nil }   // done from the file instead
            }
            let now = CACurrentMediaTime()
            if now - lastLevel > 0.06 {
                lastLevel = now
                let l = Audio.level(sb)
                DispatchQueue.main.async { self.onLevel(l) }
            }
        @unknown default: break
        }
        if let e = writer.error { self.writer = nil; DispatchQueue.main.async { self.onFailure(e) } }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { DispatchQueue.main.async { if self.stream != nil { self.onFailure(error) } } }

    func setMuted(_ m: Bool) { queue.async { self.muted = m } }

    // MARK: Timeline

    private func track() {
        // Mouse monitors need no permission, unlike keyboard ones.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.logClick() }) { clickMonitors.append(m) }
        preview.onPress = { [weak self] in self?.keys.append(($0, CACurrentMediaTime())); self?.showLive() }
        var shows = Settings.keys
        #if DEBUG
        // Checks show the panel for made up shortcuts and never listen to real ones.
        let check = ProcessInfo.processInfo.environment["GRAB_CHECK"] != nil
        if check { shows = true }
        #else
        let check = false
        #endif
        if shows {
            let p = KeyPanel(); p.avoid = { [weak self] in self?.controls() }; keyPanel = p
            previewing = preview.$text.sink { [weak self] t in guard let self else { return }; p.show(t, over: frame) }
            if !check { preview.listen(true) }
            if !check, !preview.listening { log.error("shortcuts can't be seen: not allowed") }
        }
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private var mouse: CGPoint { Geometry.flip(NSEvent.mouseLocation, primaryHeight: Capturer.primaryHeight) }
    private func logClick() {
        let p = Geometry.normalize(mouse, in: frame)
        if (0...1).contains(p.x), (0...1).contains(p.y) { clicks.append((p, CACurrentMediaTime())) }
    }
    /// Where the recording controls are now.
    var controls: () -> CGRect? = { nil }
    func pressed(_ s: String) { preview.pressed(s) }
    /// Notes every place the camera picture has been, so blur can leave it alone.
    private func followCamera() {
        guard let c = camera else { return }
        let n = c.spot(in: frame), first = spots.isEmpty
        if let l = spots.last, l.rect == n.rect, l.corner == n.corner { return }
        let now = first ? 0 : CACurrentMediaTime()
        spots.append((n.rect, n.corner, now)); live?.camera(at: n.rect, since: now)
    }
    /// Tells the video being finished on the way what is on screen now.
    private func showLive() {
        let s = strokes + (canvas?.view.live ?? [])
        guard s != shown.0 || keys.count != shown.1 else { return }
        shown = (s, keys.count)
        let k = keys.map { KeyPress($0.0, at: $0.1) }
        queue.async { self.writer?.show(strokes: s, keys: k) }
    }
    private func poll() {
        tick += 1
        showLive()
        if tick % 2 == 0 { queue.async { self.writer?.tick(at: CMClockGetTime(CMClockGetHostTimeClock())) } }
        followCamera()
        let now = CACurrentMediaTime()
        // Polling the modifier avoids asking for Accessibility access.
        let f = NSEvent.modifierFlags
        if tool != nil {
            optionSince = nil
        } else if f.contains(.option), !f.contains(.command), !f.contains(.control) {
            if optionSince == nil { optionSince = now }
            // A short delay keeps ordinary Option shortcuts out of it.
            canvas?.setDrawing(now - optionSince! > 0.15 && frame.contains(mouse))
        } else { optionSince = nil; canvas?.setDrawing(false) }

        if tick % 3 == 0 {
            let p = Geometry.normalize(mouse, in: frame)
            if cursor.last?.0 != p { cursor.append((p, now)) }
        }
        if tick % 6 == 0, camera == nil, case .window(let id, _, _) = target, let r = Capturer.frame(of: id), r != frame {
            frame = r; canvas?.place(over: r)
        }
    }

    // MARK: Stop

    @MainActor private func tearDown() {
        timer?.invalidate(); timer = nil
        clickMonitors.forEach(NSEvent.removeMonitor); clickMonitors = []
        canvas?.close(); canvas = nil
        watched = preview.listening; previewing = nil; preview.listen(false); keyPanel?.close(); keyPanel = nil
        outline?.close(); outline = nil
        camera?.close(); camera = nil
    }

    /// Stopping before the start was confirmed can fail, so wait for that first, in the background.
    @MainActor private func endStream() {
        guard let s = stream else { return }
        stream = nil
        Task { [starting] in
            _ = try? await starting?.value
            try? await s.stopCapture()
            _ = self   // the stream doesn't keep its delegate alive
            log.info("recording: stream ended")
        }
    }

    /// The newest picture, to show at once when stopping.
    func still() -> CGImage? { queue.sync { writer?.still(400) } }

    @MainActor func stop() async throws -> Recording {
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        canvas?.finishStroke(); showLive()
        tearDown()
        let w: MovieWriter? = await withCheckedContinuation { c in queue.async { let w = self.writer; self.writer = nil; c.resume(returning: w) } }
        // Frames are ignored from here on, so saving needn't wait for macOS to wind down.
        endStream()
        guard let w else { throw MovieError("The recording could not be saved.") }
        let duration = try await w.finish(at: end)
        let zero = w.origin!.seconds
        var r = Recording(id: id, duration: duration, hasMic: w.micSamples > 0, hasSystemAudio: w.systemSamples > 0)
        r.strokes = strokes.map { $0.since(zero) }.sorted { $0.start < $1.start }
        r.clicks = clicks.map { Click(point: $0.0, time: $0.1 - zero) }.filter { $0.time >= 0 && $0.time <= duration }
        r.cursor = cursor.map { CursorSample(point: $0.0, time: max(0, $0.1 - zero)) }
        r.isPrivate = privacy
        r.startedAt = w.startedAt; finished = w.finished
        r.hasWatermark = dressing.mark != nil; r.hasStamp = dressing.stamp != nil
        if watched || !keys.isEmpty { r.keys = keys.map { KeyPress($0.0, at: $0.1 - zero) }.filter { $0.time >= 0 && $0.time < duration } }
        if r.hasMic, Settings.cleanVoice {
            let to = VoiceCleaner.url(for: url), v = queue.sync { voice }
            do {
                if let v { try await v.finish(duration: duration, to: to) } else { try await VoiceCleaner.clean(master: url, duration: duration, to: to) }
                r.hasCleanVoice = true
            } catch { log.error("voice left as recorded: \(error.localizedDescription)") }
        }
        if !spots.isEmpty {
            r.camera = spots.enumerated().map { i, s in CameraSpot(rect: s.rect, corner: s.corner, start: i == 0 ? -1 : s.host - zero, end: i + 1 < spots.count ? spots[i + 1].host - zero : duration + 1) }
        }
        r.masks = await live?.finish(duration: duration)
        return r
    }

    @MainActor func cancel() async {
        tearDown()
        queue.sync { writer?.cancel(); writer = nil }
        endStream()
        try? FileManager.default.removeItem(at: url)
        voice = nil
    }
}

enum CoverImage {
    /// About one dot per 24 pixels: nothing can be read at that size.
    static func make(_ b: CVPixelBuffer, _ c: CIContext) -> CGImage? {
        let i = CIImage(cvPixelBuffer: b), w = max(1, (i.extent.width / 24).rounded()), h = max(1, (i.extent.height / 24).rounded())
        let s = i.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: 14]).transformed(by: CGAffineTransform(scaleX: w / i.extent.width, y: h / i.extent.height))
        return c.createCGImage(s, from: CGRect(x: 0, y: 0, width: w, height: h))
    }
}
