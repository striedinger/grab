import AppKit
import AVFoundation
import CoreImage
import GrabCore

/// You, on top of the recording and part of it. Shown as soon as the camera is on, before
/// anything is recorded. Drag it anywhere; tap it to fill the picture and tap again to go back.
final class CameraBubble {
    enum Shape: String, CaseIterable { case circle, rectangle, full
        var title: String { switch self { case .circle: "Circle"; case .rectangle: "Rectangle"; case .full: "Full Size" } }
        var icon: String { switch self { case .circle: "circle"; case .rectangle: "rectangle"; case .full: "rectangle.inset.filled" } }
        /// Share of the shorter side.
        var corner: CGFloat { switch self { case .circle: 0.5; case .rectangle: 0.14; case .full: 0 } }
    }
    enum Size: String, CaseIterable { case small, medium, large
        var title: String { rawValue.capitalized }
        var share: CGFloat { switch self { case .small: 0.2; case .medium: 0.28; case .large: 0.42 } }
        var most: CGFloat { switch self { case .small: 150; case .medium: 220; case .large: 340 } }
    }
    private let panel: OverlayPanel, feed: CameraFeed, view = BubbleView()
    /// The part of the screen it belongs to and where it may be, in AppKit's coordinates.
    private var area = CGRect.zero, room = CGRect.zero
    private(set) var shape: Shape, size = Settings.cameraSize, recording = false
    /// What a tap goes back to, and where that was.
    private var small: Shape, spotBefore: CGRect?
    var onShape: () -> Void = {}
    /// Whether the room behind you is blurred.
    var hidesRoom: Bool { get { feed.hidesRoom } set { feed.hidesRoom = newValue } }
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    var frame: CGRect { panel.frame }

    /// Nil when the camera can't be used. `screen` is where the choosing happens.
    init?(on screen: NSScreen) {
        guard let f = CameraFeed(layer: view.picture) else { return nil }
        feed = f; f.hidesRoom = Settings.cameraRoom
        shape = Settings.cameraShape; small = shape == .full ? .circle : shape
        panel = OverlayPanel(frame: .zero, level: .screenSaver)
        panel.acceptsKey = false
        view.toolTip = "Drag to move. Tap for full size. Right-click for more."
        view.setAccessibilityElement(true); view.setAccessibilityRole(.button); view.setAccessibilityLabel("Your camera"); view.setAccessibilityHelp("Press to switch between a small picture and full size.")
        view.onTap = { [weak self] in self?.tap() }
        view.onDrag = { [weak self] by in self?.drag(by) }
        view.onDropped = { [weak self] in self?.settle() }
        view.menuItems = { [weak self] in self?.choices() ?? NSMenu() }
        panel.contentView = view
        belong(to: screen.frame, screen)
        put(home(), animated: false)
    }

    private func belong(to r: CGRect, _ s: NSScreen?) {
        area = r
        let free = s.map { r.intersection($0.visibleFrame) } ?? r
        room = free.width > 120 && free.height > 120 ? free : r   // clear of the Dock and menu bar
        // While choosing it sits above the capture bar's sheet. While recording, a small picture
        // stays above the drawings so it can be grabbed, and a full one goes below them.
        panel.level = !recording ? NSWindow.Level(NSWindow.Level.screenSaver.rawValue + 1) : NSWindow.Level(NSWindow.Level.floating.rawValue + (shape == .full ? 0 : 2))
    }
    /// From here on it belongs to the recorded area, given with a top-left origin.
    func begin(in target: CGRect) {
        recording = true
        let r = Geometry.flip(target, primaryHeight: Capturer.primaryHeight), old = shape == .full ? spotBefore ?? home(.circle) : panel.frame
        belong(to: r, NSScreen.screens.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) })
        // It stays where you put it, unless that isn't being recorded.
        let z = measure(small), keep = r.contains(CGPoint(x: old.midX, y: old.midY))
        let spot = inside(keep ? CGRect(x: old.midX - z.width / 2, y: old.midY - z.height / 2, width: z.width, height: z.height) : CGRect(x: room.minX + 20, y: room.minY + 20, width: z.width, height: z.height))
        spotBefore = spot
        put(shape == .full ? area : spot, animated: false)
        panel.orderFrontRegardless()
    }

    private func measure(_ s: Shape) -> CGSize {
        let k = min(size.most, max(80, min(area.width, area.height) * size.share)).rounded()
        return s == .rectangle ? CGSize(width: (k * 1.36).rounded(), height: (k * 1.02).rounded()) : CGSize(width: k, height: k)
    }
    /// Where it starts. While choosing, full size leaves room around it to click and drag.
    private func home(_ s: Shape? = nil) -> CGRect {
        if (s ?? shape) == .full {
            if recording { return area }
            let k = 0.6, h = area.height * k
            return CGRect(x: area.midX - area.width * k / 2, y: area.maxY - area.height * 0.08 - h, width: area.width * k, height: h).integral
        }
        let z = measure(s ?? shape)
        return inside(CGRect(x: room.minX + 28, y: room.minY + 28, width: z.width, height: z.height))
    }
    private func inside(_ r: CGRect) -> CGRect {
        let m: CGFloat = 8
        return CGRect(x: max(room.minX + m, min(r.minX, room.maxX - r.width - m)), y: max(room.minY + m, min(r.minY, room.maxY - r.height - m)), width: r.width, height: r.height).integral
    }
    private func put(_ r: CGRect, animated: Bool) {
        let from = panel.frame, scale = panel.screen?.backingScaleFactor ?? 2
        let corner = shape == .full && !recording ? 0.03 : shape.corner, border: CGFloat = shape == .full && recording ? 0 : 3
        let most = CGSize(width: max(from.width, r.width) * scale, height: max(from.height, r.height) * scale), final = CGSize(width: r.width * scale, height: r.height * scale)
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { feed.aim(final); view.look(corner, border); panel.setFrame(r, display: true); return }
        feed.aim(most)
        view.morph(from: from.size, to: r.size, corner, border)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.28; c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(r, display: true)
        } completionHandler: { [weak self] in
            guard let self, panel.frame == r else { return }
            view.look(corner, border); feed.aim(final)
        }
    }

    private func tap() { change(shape: shape == .full ? small : .full) }
    private func drag(_ by: CGSize) {
        guard shape != .full else { return }
        panel.setFrameOrigin(CGPoint(x: panel.frame.minX + by.width, y: panel.frame.minY + by.height))
    }
    /// Left outside the recorded area it would be missing from the video, so it comes back in.
    private func settle() { let r = inside(panel.frame); if shape != .full, r != panel.frame { panel.setFrame(r, display: true, animate: true) } }

    func change(shape s: Shape? = nil, size z: Size? = nil) {
        if let z { size = z; Settings.cameraSize = z }
        if let s, s != shape {
            if s == .full { spotBefore = panel.frame } else { small = s }
            let wasFull = shape == .full
            shape = s; Settings.cameraShape = s
            belong(to: area, panel.screen)
            panel.orderFrontRegardless()
            onShape()
            if s == .full { put(home(), animated: true); return }
            if wasFull { put(resized(spotBefore ?? home()), animated: true); return }
        }
        if shape != .full { put(resized(panel.frame), animated: true) }
    }
    /// Grows and shrinks from the corner of the area it is nearest to.
    private func resized(_ o: CGRect) -> CGRect {
        let n = measure(shape)
        return inside(CGRect(x: o.midX < room.midX ? o.minX : o.maxX - n.width, y: o.midY < room.midY ? o.minY : o.maxY - n.height, width: n.width, height: n.height))
    }
    private func choices() -> NSMenu {
        let m = NSMenu()
        for s in Shape.allCases { m.addItem(Choice(s.title, on: s == shape) { [weak self] in self?.change(shape: s) }) }
        m.addItem(.separator())
        for z in Size.allCases { m.addItem(Choice(z.title, on: z == size) { [weak self] in self?.change(size: z) }) }
        m.addItem(.separator())
        m.addItem(Choice("Blur Room", on: hidesRoom) { [weak self] in self?.hidesRoom.toggle(); Settings.cameraRoom = self?.hidesRoom ?? false })
        return m
    }

    /// Where it is inside a recorded area given with a top-left origin.
    func spot(in frame: CGRect) -> (rect: CGRect, corner: Double) {
        let r = Geometry.flip(panel.frame, primaryHeight: Capturer.primaryHeight), o = Geometry.normalize(r.origin, in: frame)
        return (CGRect(x: o.x, y: o.y, width: r.width / frame.width, height: r.height / frame.height), Double(view.corner))
    }

    func show() { panel.orderFrontRegardless(); feed.start() }
    /// Returns once there is a picture, so the video never opens on an empty shape.
    @MainActor func ready() async {
        let t = CACurrentMediaTime()
        while !feed.arrived, CACurrentMediaTime() - t < 3 { try? await Task.sleep(for: .milliseconds(15)) }
        log.info("camera waited \((CACurrentMediaTime() - t) * 1000, format: .fixed(precision: 0)) ms, picture \(self.feed.arrived)")
    }
    func close() { feed.stop(); panel.close() }

    #if DEBUG
    /// A press at its middle, moved by some points, as events sent only to this view.
    @MainActor func press(moving by: CGSize = .zero) async {
        func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        let c = CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        view.mouseDown(with: e(.leftMouseDown, c))
        // The window follows, so each step is again measured from where it was grabbed.
        if by != .zero { for _ in 0..<5 { view.mouseDragged(with: e(.leftMouseDragged, CGPoint(x: c.x + by.width / 5, y: c.y + by.height / 5))); try? await Task.sleep(for: .milliseconds(20)) } }
        view.mouseUp(with: e(.leftMouseUp, c))
        try? await Task.sleep(for: .milliseconds(450))
    }
    #endif
}

private final class BubbleView: NSView {
    let picture = CALayer()
    var onTap: () -> Void = {}, onDrag: (CGSize) -> Void = { _ in }, onDropped: () -> Void = {}, menuItems: () -> NSMenu = { NSMenu() }
    private(set) var corner: CGFloat = 0.5
    private var path: (CGFloat, CGFloat, CGFloat, CGFloat)?   // widths and corners at both ends
    private var grabbed: CGPoint?, moved = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        picture.masksToBounds = true; picture.contentsGravity = .resizeAspectFill
        picture.minificationFilter = .trilinear
        picture.borderColor = .white; picture.backgroundColor = CGColor(gray: 0.12, alpha: 1)
        layer!.addSublayer(picture)
    }
    required init?(coder: NSCoder) { fatalError() }

    func look(_ c: CGFloat, _ border: CGFloat) { path = nil; corner = c; picture.borderWidth = border; arrange() }
    func morph(from a: CGSize, to b: CGSize, _ c: CGFloat, _ border: CGFloat) { path = (a.width, b.width, corner, c); picture.borderWidth = max(border, 0) }
    private func arrange() {
        if let (a, b, c, d) = path, a != b { corner = c + (d - c) * min(1, max(0, (bounds.width - a) / (b - a))) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = bounds; picture.cornerRadius = corner * min(bounds.width, bounds.height)
        CATransaction.commit()
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); arrange() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onTap(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) { rightMouseDown(with: e); return }
        grabbed = e.locationInWindow; moved = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard let g = grabbed else { return }
        let p = e.locationInWindow, d = CGSize(width: p.x - g.x, height: p.y - g.y)
        guard moved || hypot(d.width, d.height) > 3 else { return }
        moved = true; onDrag(d)
    }
    override func mouseUp(with e: NSEvent) {
        guard grabbed != nil else { return }
        grabbed = nil
        if moved { onDropped() } else { onTap() }
    }
    override func rightMouseDown(with e: NSEvent) { NSMenu.popUpContextMenu(menuItems(), with: e, for: self) }
}

/// The camera's pictures, mirrored and scaled down with a proper filter to exactly the pixels
/// they are shown at. Leaving that to the screen makes hair and edges shimmer.
private final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession(), layer: CALayer, queue = DispatchQueue(label: "camera", qos: .userInteractive), lock = NSLock()
    private let context = CIContext(options: [.cacheIntermediates: false]), space = CGColorSpace(name: CGColorSpace.sRGB)!
    private var room = false, blur: RoomBlur?   // the blur belongs to the queue
    var hidesRoom: Bool { get { lock.withLock { room } } set { lock.withLock { room = newValue } } }
    private var target = CGSize(width: 440, height: 440), test: DispatchSourceTimer?, fake = false
    /// Main thread.
    private(set) var arrived = false

    init?(layer: CALayer) {
        self.layer = layer
        super.init()
        #if DEBUG
        // Checks never switch the real camera on.
        fake = ProcessInfo.processInfo.environment["GRAB_SNAP"] != nil
        #endif
        if fake { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized, let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) else { return nil }
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration(); defer { session.commitConfiguration() }
        session.addInput(i)
        guard session.canAddOutput(out) else { return nil }
        session.addOutput(out)
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
    }
    func aim(_ s: CGSize) { lock.withLock { target = CGSize(width: max(2, s.width.rounded()), height: max(2, s.height.rounded())) } }
    func start() {
        #if DEBUG
        if fake { startTest(); return }
        #endif
        queue.async { [session] in if !session.isRunning { session.startRunning() } }
    }
    func stop() { test?.cancel(); test = nil; queue.async { [session] in if session.isRunning { session.stopRunning() } } }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) { if let p = b.imageBuffer { take(CIImage(cvPixelBuffer: p)) } }
    private func take(_ i: CIImage) {
        let to = lock.withLock { target }, w = i.extent.width, h = i.extent.height
        let k = max(to.width / w, to.height / h), cut = CGRect(x: (w - to.width / k) / 2, y: (h - to.height / k) / 2, width: to.width / k, height: to.height / k)
        var out = i.cropped(to: cut).transformed(by: CGAffineTransform(translationX: -cut.minX, y: -cut.minY))
            .transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(CGAffineTransform(translationX: cut.width, y: 0)))
        // Never enlarged here: that adds nothing.
        if k < 1 { out = out.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k]) }
        let s = min(k, 1), box = CGRect(x: 0, y: 0, width: (cut.width * s).rounded(.down), height: (cut.height * s).rounded(.down))
        // At the size it is shown, which is much less to blur.
        if hidesRoom { if blur == nil { blur = RoomBlur() }; 
            let place = CGAffineTransform(translationX: -cut.minX, y: -cut.minY).concatenating(CGAffineTransform(scaleX: -1, y: 1)).concatenating(CGAffineTransform(translationX: cut.width, y: 0)).concatenating(CGAffineTransform(scaleX: s, y: s))
            out = blur!.apply(to: out.cropped(to: box), whole: i, place: place)
        } else { blur = nil }
        guard let g = context.createCGImage(out, from: box, format: .RGBA8, colorSpace: space) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true); layer.contents = g; CATransaction.commit()
            arrived = true
        }
    }

    #if DEBUG
    /// Stands in for the camera: full HD with fine detail that moves, which rough scaling or heavy compression would smear.
    private func startTest() {
        guard test == nil else { return }
        // Or a still portrait, to see the blurred room.
        if let f = ProcessInfo.processInfo.environment["GRAB_FACE"], let i = CIImage(contentsOf: URL(fileURLWithPath: f)) {
            let t = DispatchSource.makeTimerSource(queue: queue); var n = 0, spent = 0.0
            t.schedule(deadline: .now(), repeating: 1.0 / 30)
            t.setEventHandler { [weak self] in let a = CACurrentMediaTime(); self?.take(i); n += 1; if n > 10 { spent += CACurrentMediaTime() - a }; if n == 60 { print("SNAP camera frame with blurred room: \(Int(spent * 20)) ms") } }
            t.resume(); test = t; return
        }
        let c = CGContext(data: nil, width: 2200, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in stride(from: 0, to: 2200, by: 16) {
            let on = (x / 16) % 2 == 0
            for y in stride(from: 0, to: 1080, by: 24) { c.setFillColor(CGColor(srgbRed: on ? 0.95 : 0.1, green: on ? 0.55 + 0.3 * CGFloat(y) / 1080 : 0.15, blue: on ? 0.2 : 0.5, alpha: 1)); c.fill(CGRect(x: x, y: y, width: 16, height: 24)) }
        }
        let i = CIImage(cgImage: c.makeImage()!), t = DispatchSource.makeTimerSource(queue: queue)
        var n = 0
        t.schedule(deadline: .now(), repeating: 1.0 / 30)
        t.setEventHandler { [weak self] in n += 1; let x = CGFloat(n * 3 % 240); self?.take(i.cropped(to: CGRect(x: x, y: 0, width: 1920, height: 1080)).transformed(by: CGAffineTransform(translationX: -x, y: 0))) }
        t.resume(); test = t
    }
    #endif
}

private final class Choice: NSMenuItem {
    private let act: () -> Void
    init(_ t: String, on: Bool, _ f: @escaping () -> Void) { act = f; super.init(title: t, action: #selector(run), keyEquivalent: ""); target = self; state = on ? .on : .off }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { act() }
}
