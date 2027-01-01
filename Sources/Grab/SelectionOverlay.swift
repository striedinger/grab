import AppKit
import Carbon.HIToolbox
import GrabCore
import SwiftUI

final class OverlayPanel: NSPanel {
    init(frame: CGRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        hidesOnDeactivate = false; isReleasedWhenClosed = false; animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    var acceptsKey = true
    override var canBecomeKey: Bool { acceptsKey }
}

/// Click a window or drag a region, on any display. Panels are kept between uses so
/// that showing them is only a matter of ordering them front.
final class SelectionOverlay: ObservableObject {
    enum Mode { case shot, scroll, record }
    var onPick: (Target, Mode) -> Void = { _, _ in }
    /// Shown, hidden, switched to recording, or the camera was turned on or off.
    var onChange: () -> Void = {}
    /// Showing shortcuts was just turned on.
    var onKeys: () -> Void = {}
    private(set) var visible = false
    /// Shortcuts are shown here already, so you can see that it works before recording.
    let keys = KeyPreview()
    func syncKeys() { keys.listen(visible && mode == .record && Settings.keys) }
    @Published private(set) var mode = Mode.shot
    /// Where the buttons are in the window, from its top left; everywhere else belongs to the drag.
    var buttons = CGRect.zero
    fileprivate var windows: [WindowInfo] = []
    private var panels: [(OverlayPanel, SelectionView)] = []

    func prepare() {
        panels.forEach { $0.0.close() }
        panels = NSScreen.screens.map { s in
            let p = OverlayPanel(frame: s.frame, level: .screenSaver)
            p.acceptsMouseMovedEvents = true
            let v = SelectionView(owner: self, screen: s)
            p.contentView = v
            v.layoutSubtreeIfNeeded()   // so the first use is as quick as the rest
            return (p, v)
        }
    }

    func show(_ mode: Mode) {
        if panels.count != NSScreen.screens.count || zip(panels, NSScreen.screens).contains(where: { $0.0.frame != $1.frame }) { prepare() }
        self.mode = mode
        windows = Capturer.windows()
        visible = true
        let mouse = NSEvent.mouseLocation
        for (p, v) in panels {
            v.reset()
            v.showsBar = NSMouseInRect(mouse, p.frame, false)
            p.orderFrontRegardless()
            if NSMouseInRect(mouse, p.frame, false) { p.makeKey(); p.makeFirstResponder(v); _ = v }
        }
        NSCursor.crosshair.set()
        syncKeys(); onChange()
        MainActor.assumeIsolated { Capturer.prepare() }
    }
    func setMode(_ m: Mode) { mode = m; panels.forEach { $0.1.refresh() }; syncKeys(); onChange() }
    fileprivate func moveBar(to v: SelectionView) { panels.forEach { $0.1.showsBar = $0.1 === v } }
    func hide() {
        guard visible else { return }
        visible = false
        panels.forEach { $0.0.orderOut(nil) }
        NSCursor.arrow.set()
        syncKeys()
        if !picking { onChange() }
    }
    #if DEBUG
    func hold(at p: CGPoint) { for (w, v) in panels { v.pretendHold(at: w.convertPoint(fromScreen: p)) } }
    /// Sends real mouse events to the first display's view, without touching the actual mouse.
    @MainActor func play(_ points: [CGPoint], hold: Double) async {
        guard let (w, v) = panels.first else { return }
        func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: w.convertPoint(fromScreen: p), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        v.mouseDown(with: e(.leftMouseDown, points[0]))
        try? await Task.sleep(for: .seconds(hold))
        for p in points.dropFirst() { v.mouseDragged(with: e(.leftMouseDragged, p)) }
        v.mouseUp(with: e(.leftMouseUp, points.last!))
    }
    /// Where a click at this point would land.
    func hits(_ p: CGPoint) -> String { panels.first.map { w, v in let h = v.hitTest(w.convertPoint(fromScreen: p)); return h === v ? "capture" : h == nil ? "nothing (\(w.convertPoint(fromScreen: p)) in \(v.frame))" : "button" } ?? "none" }
    var barButtons: CGRect? { panels.first.map { w, v in v.buttonsOnScreen } }
    #endif
    fileprivate func pick(_ t: Target) { let m = mode; picking = true; hide(); picking = false; onPick(t, m) }
    /// The camera shown while choosing goes on into the recording.
    private var picking = false
}

/// Lets a control react to the first click although its panel never activates the app.
final class ClickThroughHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Takes clicks on its buttons only, so a drag can start right beside them.
final class BarHost: NSHostingView<CaptureBar> {
    private weak var overlay: SelectionOverlay?
    init(_ o: SelectionOverlay) { overlay = o; super.init(rootView: CaptureBar(overlay: o)); sizingOptions = [] }
    @available(*, unavailable) required init(rootView: CaptureBar) { fatalError() }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard let window, let superview else { return nil }
        var q = superview.convert(p, to: nil)
        q.y = window.frame.height - q.y
        return overlay?.buttons.contains(q) == true ? super.hitTest(p) : nil
    }
}

/// Where shortcuts appear while choosing what to record.
private struct KeySample: View {
    @ObservedObject var keys: KeyPreview
    var body: some View {
        Group {
            if let t = keys.text, let (i, _) = KeyPress.picture(t, size: CGSize(width: 1600, height: 1600)) {
                Image(decorative: i, scale: 2)
            } else {
                Text(KeyWatcher.allowed ? "Press a shortcut, such as ⌘K, to try it. Typing is never shown." : "macOS isn’t letting shortcuts be seen yet. Click Keys to allow it.").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 32).background(.black.opacity(0.55), in: .capsule)
            }
        }.frame(height: 78, alignment: .bottom)
    }
}

/// The only chrome while choosing what to capture. Everything on it is named.
struct CaptureBar: View {
    @ObservedObject var overlay: SelectionOverlay
    @AppStorage("mic") private var mic = true
    @AppStorage("camera") private var camera = false
    @AppStorage("cameraShape") private var shape = CameraBubble.Shape.circle
    @AppStorage("cameraRoom") private var room = false
    @AppStorage("showKeys") private var keys = false
    @AppStorage("privacy") private var privacy = false
    @Namespace private var space
    var body: some View {
        VStack(spacing: 14) {
            if overlay.mode == .record, keys { KeySample(keys: overlay.keys).transition(.opacity) }
            Text(overlay.mode == .scroll ? "Drag over the part that scrolls, or hold for a window  ·  Esc to cancel" : "Drag an area  ·  Click for full screen  ·  Hold for a window  ·  Esc to cancel").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 5)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        segment("Screenshot", "camera.viewfinder", .shot)
                        segment("Scrolling", "arrow.up.and.down.text.horizontal", .scroll)
                        segment("Record", "record.circle", .record)
                    }.padding(4).glassEffect(.regular.interactive(), in: .capsule)
                    Chip(title: "Blur", icon: "eye.slash.fill", offIcon: "eye", on: privacy, help: "Blur names, numbers, IDs and photos") { privacy.toggle() }
                    if overlay.mode == .record {
                        Chip(title: "Mic", icon: "mic.fill", offIcon: "mic.slash", on: mic, help: "Record your voice") { mic.toggle() }
                        Chip(title: "Keys", icon: "command", offIcon: "command", on: keys && KeyWatcher.allowed, help: "Show the shortcuts you press, never what you type") {
                            // Also when it was on but macOS no longer allows it.
                            keys = !(keys && KeyWatcher.allowed)
                            if keys { overlay.onKeys() }
                            overlay.syncKeys()
                        }
                        Chip(title: "Camera", icon: "video.fill", offIcon: "video.slash", on: camera, help: "Show yourself in the video") { camera.toggle(); overlay.onChange() }
                        if camera {
                            Chip(title: shape.title, icon: shape.icon, offIcon: shape.icon, on: false, help: "How your camera is shown. Click to change it.") {
                                let all = CameraBubble.Shape.allCases
                                shape = all[(all.firstIndex(of: shape)! + 1) % all.count]; overlay.onChange()
                            }
                                .accessibilityLabel("Camera shape").accessibilityValue(shape.title)
                            Chip(title: "Blur Room", icon: "person.crop.rectangle.fill", offIcon: "person.crop.rectangle", on: room, help: "Blur everything behind you") { room.toggle(); overlay.onChange() }
                        }
                    }
                }.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.buttons = $0 }
            }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.snappy(duration: 0.22), value: overlay.mode).animation(.snappy(duration: 0.22), value: camera)
    }
    private func segment(_ name: String, _ icon: String, _ mode: SelectionOverlay.Mode) -> some View {
        let on = overlay.mode == mode
        return Button { overlay.setMode(mode) } label: {
            Label(name, systemImage: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? Color.white : .primary)
                .padding(.horizontal, 15).frame(height: Chip.height - 8)
                .background { if on { Capsule().fill(mode == .record ? Color.recording : .accentColor).matchedGeometryEffect(id: "mode", in: space) } }
                .contentShape(Capsule())
        }.buttonStyle(.plain).help("Or press \(mode == .shot ? 1 : mode == .scroll ? 2 : 3)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

final class SelectionView: NSView {
    private unowned let owner: SelectionOverlay
    private let screen: NSScreen
    private let dim = CAShapeLayer(), border = CAShapeLayer(), pill = CALayer(), words = CATextLayer()
    private let bar: BarHost
    var showsBar = false { didSet { bar.isHidden = !showsBar || start != nil } }
    private static let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
    private var holding = false, hold: Timer?
    private var start: CGPoint?, dragged: CGRect?, hovered: WindowInfo?

    init(owner: SelectionOverlay, screen: NSScreen) {
        self.owner = owner; self.screen = screen
        bar = BarHost(owner)
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.2)
        border.fillColor = nil; border.lineWidth = 3
        words.contentsScale = screen.backingScaleFactor
        words.font = Self.font; words.fontSize = Self.font.pointSize
        words.alignmentMode = .center; words.foregroundColor = .white
        pill.backgroundColor = CGColor(gray: 0.08, alpha: 0.86); pill.cornerRadius = 16; pill.cornerCurve = .continuous
        pill.addSublayer(words)
        for l in [dim, border, pill, words] { l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "strokeColor": NSNull()] }
        for l in [dim, border, pill] { layer!.addSublayer(l) }
        // Clear of the Dock, on the axis the eye already uses for it.
        bar.frame = CGRect(x: bounds.midX - min(560, bounds.width / 2), y: screen.visibleFrame.minY - screen.frame.minY + 16, width: min(1120, bounds.width), height: 220)
        bar.autoresizingMask = [.minXMargin, .maxXMargin]
        addSubview(bar)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    func pretendHold(at p: CGPoint) { holding = true; hover(at: p) }
    var buttonsOnScreen: CGRect { let b = owner.buttons; return CGRect(x: screen.frame.minX + b.minX, y: screen.frame.maxY - b.maxY, width: b.width, height: b.height) }
    #endif
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func reset() { hold?.invalidate(); holding = false; start = nil; dragged = nil; hovered = nil; refresh() }

    /// View coordinates to global top-left ones, and back.
    private func global(_ r: CGRect) -> CGRect { Geometry.flip(r.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), primaryHeight: Capturer.primaryHeight) }
    private func local(_ r: CGRect) -> CGRect { Geometry.flip(r, primaryHeight: Capturer.primaryHeight).offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }

    func hover(at p: CGPoint) {
        let g = global(CGRect(origin: p, size: .zero)).origin
        hovered = owner.windows.first { $0.frame.contains(g) }
        refresh()
    }

    /// Shows exactly what letting go would take, and says so.
    func refresh() {
        let selection = dragged ?? (holding ? hovered.map { local($0.frame).intersection(bounds) } ?? bounds : nil)
        let path = CGMutablePath()
        path.addRect(bounds)
        if let s = selection, !s.isNull {
            let radius: CGFloat = dragged == nil ? min(16, s.width / 2, s.height / 2) : 0
            path.addRoundedRect(in: s, cornerWidth: radius, cornerHeight: radius)
            border.path = CGPath(roundedRect: s.insetBy(dx: 1.5, dy: 1.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
            let verb = owner.mode == .record ? "Record" : "Capture"
            let text = dragged.map { "\(Int($0.width)) × \(Int($0.height))" } ?? "\(verb) \(hovered.map { $0.app ?? "window" } ?? "full screen")"
            words.string = text
            let w = ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) + 32
            // In the middle of what it names; beside a drag, so the corner stays visible.
            let y = dragged == nil ? s.midY - 16 : s.minY > 48 ? s.minY - 42 : s.minY + 10
            pill.frame = CGRect(x: min(max(s.midX - w / 2, 4), bounds.width - w - 4).rounded(), y: max(4, y).rounded(), width: w, height: 32)
            words.frame = CGRect(x: 0, y: -7, width: w, height: 32)
        }
        border.isHidden = selection == nil; pill.isHidden = selection == nil
        border.strokeColor = owner.mode == .record ? NSColor.systemRed.cgColor : NSColor.controlAccentColor.cgColor
        dim.path = path
        bar.isHidden = !showsBar || start != nil
    }

    override func mouseMoved(with e: NSEvent) { if window?.isKeyWindow == false { window?.makeKey() } }
    override func mouseEntered(with e: NSEvent) { window?.makeKey(); window?.makeFirstResponder(self); owner.moveBar(to: self) }

    // Drag: an area. Click: the full screen. Hold: the window under the pointer.
    static let holdTime = 0.35
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        start = p
        hold?.invalidate()
        let t = Timer(timeInterval: Self.holdTime, repeats: false) { [weak self] _ in
            guard let self, start != nil, dragged == nil else { return }
            holding = true; hover(at: p)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        RunLoop.main.add(t, forMode: .common); hold = t
        refresh()
    }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        // Still holding: slide to another window to take that one.
        if holding { hover(at: p); return }
        // A hand is never perfectly still, so a hold survives a few points of movement.
        guard dragged != nil || hypot(p.x - s.x, p.y - s.y) > 5 else { return }
        hold?.invalidate()
        dragged = Geometry.rect(from: s, to: p).intersection(bounds)
        refresh()
    }
    override func mouseUp(with e: NSEvent) {
        guard start != nil else { return }
        hold?.invalidate()
        let area = dragged, held = holding, w = hovered
        start = nil
        if let d = area {
            guard d.width >= 8, d.height >= 8 else { reset(); return }
            owner.pick(.region(global(d.integral), display: screen.displayID))
        } else if held, let w { owner.pick(.window(id: w.id, frame: w.frame, app: w.app)) } else { fullScreen() }
    }
    override func rightMouseDown(with e: NSEvent) { owner.hide() }
    private func fullScreen() { owner.pick(.region(global(bounds), display: screen.displayID)) }

    override func keyDown(with e: NSEvent) {
        switch Int(e.keyCode) {
        case kVK_Escape: owner.hide()
        case kVK_Return, kVK_ANSI_KeypadEnter: fullScreen()
        case kVK_ANSI_R, kVK_Tab: owner.setMode(owner.mode == .shot ? .scroll : owner.mode == .scroll ? .record : .shot)
        case kVK_ANSI_1: owner.setMode(.shot)
        case kVK_ANSI_2: owner.setMode(.scroll)
        case kVK_ANSI_3: owner.setMode(.record)
        default: break
        }
    }
}
