import AppKit
import GrabCore
import SwiftUI

/// The things that help explain what is on screen, by the names people use for them.
enum DrawTool {
    static let all: [(Stroke.Kind, String, String, String)] = [
        (.arrow, "arrow.up.right", "Arrow", "Drag to point at something, or just click it"),
        (.box, "rectangle", "Box", "Drag around something"),
        (.spotlight, "circle.dashed", "Spotlight", "Drag around something to dim the rest"),
        (.text, "textformat", "Text", "Click and type"),
        (.freehand, "scribble", "Pen", "Draw freely")]
}

struct DrawTools: View {
    let tool: Stroke.Kind?, pick: (Stroke.Kind?) -> Void
    /// The system's color window would get in the way while recording.
    var custom = false
    @State var choosing = false
    @AppStorage("ink") private var rgb = Ink.red.rgb
    var body: some View {
        HStack(spacing: 0) {
            if choosing { InkChoices(rgb: $rgb, height: 38, custom: custom) { choosing = false } } else { tools }
        }.padding(3).glassEffect(.regular.interactive(), in: .capsule).animation(.snappy(duration: 0.18), value: choosing)
    }
    @ViewBuilder private var tools: some View {
            ForEach(DrawTool.all, id: \.0) { k, icon, name, help in
                let on = tool == k
                Button { pick(on ? nil : k) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: icon).font(.system(size: 14, weight: .semibold)).frame(height: 17)
                        Text(name).font(.system(size: 10, weight: .medium))
                    }.foregroundStyle(on ? Color.white : .primary).frame(width: 58, height: 38)
                        .background(on ? Color.accentColor : .clear, in: .capsule).contentShape(Capsule())
                }.buttonStyle(.plain).help(on ? "Click again when you are done" : help).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
            }
            InkDot(ink: Ink(rgb), size: 38) { choosing = true }
    }
}

/// Transparent sheet over the recorded area. It ignores the mouse until a tool is picked or
/// Option is held, and is never part of the captured video.
final class DrawingCanvas {
    var onStroke: (Stroke) -> Void = { _ in }, onDone: () -> Void = {}
    private let panel: OverlayPanel
    let view: CanvasView
    private var picked = false

    init() {
        // Below the recording controls, so they stay clickable while drawing.
        panel = OverlayPanel(frame: .zero, level: NSWindow.Level(NSWindow.Level.floating.rawValue + 1))
        panel.acceptsKey = false
        view = CanvasView()
        panel.contentView = view
        panel.ignoresMouseEvents = true
        view.onStroke = { [weak self] in self?.onStroke($0) }
        view.onDone = { [weak self] in self?.onDone() }
    }
    func place(over r: CGRect) {
        panel.setFrame(Geometry.flip(r, primaryHeight: Capturer.primaryHeight), display: true)
        panel.orderFrontRegardless()
    }
    /// Marks stay until the tool is put down, so there is time to talk about them.
    func pick(_ k: Stroke.Kind?) {
        if let k {
            view.use(k, .stay); picked = true
            panel.ignoresMouseEvents = false
            panel.acceptsKey = true; panel.makeKey(); panel.makeFirstResponder(view)
        } else if picked {
            picked = false
            view.release()
            panel.ignoresMouseEvents = true
            view.armed = false
            panel.acceptsKey = false
            // Hands the keyboard back to the app being shown.
            if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
            NSCursor.arrow.set()
        }
    }
    /// Option held for a moment: a quick mark that fades by itself.
    func setDrawing(_ on: Bool) {
        guard !picked else { return }
        if !on, view.isDrawing { return }   // let a mark end with the mouse button
        guard panel.ignoresMouseEvents == on else { return }
        panel.ignoresMouseEvents = !on
        if on { view.use(.arrow, .fade) } else { view.armed = false }
        (on ? NSCursor.crosshair : .arrow).set()
    }
    func showHidden(_ r: [CGRect], _ i: CGImage?) { view.cover(r, i) }
    func finishStroke() { view.finish(); view.release() }
    func close() { view.stop(); panel.close() }
}

final class CanvasView: NSView, NSTextFieldDelegate {
    /// How long a mark lasts: a moment, until the tool is put down, or handed on at once.
    enum Life { case fade, stay, once }
    /// Normalized points, host times.
    var onStroke: (Stroke) -> Void = { _ in }, onDone: () -> Void = {}, onUndo: () -> Void = {}
    var armed = false { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    private var tool = Stroke.Kind.arrow, life = Life.fade
    private var covers: [CALayer] = []
    private var kept: [Stroke] = [], fading: [Stroke] = [], points: [CGPoint] = [], times: [Double] = []
    private var link: CADisplayLink?, field: NSTextField?, typedInk = Ink.red, typedFrom = 0.0, typedAt = CGPoint.zero
    var isDrawing: Bool { !points.isEmpty }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair) }

    func use(_ k: Stroke.Kind, _ l: Life) { commitText(); tool = k; life = l; armed = true }

    /// One tiny picture of the whole screen, stretched under every blurred spot by the GPU.
    func cover(_ rects: [CGRect], _ i: CGImage?) {
        wantsLayer = true
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        while covers.count < rects.count { let l = CALayer(); l.magnificationFilter = .linear; l.cornerRadius = 5; l.cornerCurve = .continuous; l.masksToBounds = true; l.zPosition = -1; layer?.addSublayer(l); covers.append(l) }
        for (n, l) in covers.enumerated() {
            guard n < rects.count, let i else { l.isHidden = true; continue }
            let r = rects[n]
            l.isHidden = false; l.contents = i
            l.frame = CGRect(x: r.minX * bounds.width, y: r.minY * bounds.height, width: r.width * bounds.width, height: r.height * bounds.height)
            l.contentsRect = r
        }
    }

    private func add(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        points.append(CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))); times.append(CACurrentMediaTime())
        run()
    }
    override func mouseDown(with e: NSEvent) {
        let typing = field != nil
        commitText()
        if tool == .text { if !typing || life == .stay { type(at: convert(e.locationInWindow, from: nil)) }; return }
        points = []; times = []; add(e)
    }
    override func mouseDragged(with e: NSEvent) { if isDrawing { add(e) } }
    override func mouseUp(with e: NSEvent) { if isDrawing { add(e); finish() } }
    override func keyDown(with e: NSEvent) {
        let undo = e.charactersIgnoringModifiers == "z" && e.modifierFlags.contains(.command)
        if e.keyCode == 53 { onDone() } else if undo || e.keyCode == 51 { if !kept.isEmpty { kept.removeLast(); needsDisplay = true; onUndo() } } else { super.keyDown(with: e) }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard field == nil, !kept.isEmpty, e.charactersIgnoringModifiers == "z", e.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: e) }
        keyDown(with: e); return true
    }

    private func current() -> Stroke? {
        guard let a = points.first, let z = points.last else { return nil }
        let still = points.allSatisfy { hypot($0.x - a.x, $0.y - a.y) < 5 }
        var p = points, t = times, k = tool
        if still {
            if tool == .arrow {
                // Just clicked: the arrow comes in from the side with the most room.
                let d = min(bounds.width, bounds.height) * 0.13
                p = [CGPoint(x: z.x + (z.x > bounds.midX ? -d : d), y: z.y + (z.y > bounds.midY ? -d : d)), z]; t = [times[0], times[0]]
            } else { k = .pulse }
        } else if k != .freehand { p = [a] + points.dropFirst(); }
        return Stroke(kind: k, points: p.map { Geometry.normalize($0, in: bounds) }, times: t, color: Settings.ink)
    }
    /// What is on screen and not handed over yet, for the video being made meanwhile.
    var live: [Stroke] {
        var out = kept
        // A press that hasn't moved may still become a drag.
        if var c = current(), points.count > 2 || CACurrentMediaTime() - times[0] > 0.3 { c.until = .infinity; out.append(c) }
        if let f = field, !f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let p = Geometry.normalize(typedAt, in: bounds), now = CACurrentMediaTime()
            out.append(Stroke(kind: .text, points: [p, p], times: [min(typedFrom, now - 1), now - 0.01], text: f.stringValue, until: .infinity, color: typedInk))
        }
        return out
    }
    func finish() {
        guard let s = current() else { return }
        points = []; times = []
        finished(s)
    }
    private func finished(_ s: Stroke) {
        var s = s
        switch life {
        case .fade: fading.append(s); onStroke(s)
        case .stay: s.until = .infinity; kept.append(s)
        case .once: onStroke(s); s.until = CACurrentMediaTime() + 0.6; fading.append(s)   // until the player shows it
        }
        run()
    }
    /// The tool was put down: what is on screen fades and goes into the recording.
    func release() {
        commitText()
        let now = CACurrentMediaTime()
        for var s in kept { s.until = now; onStroke(s); fading.append(s) }
        kept = []
        run()
    }

    // MARK: Typing

    private func type(at p: CGPoint) {
        let f = NSTextField(), size = bounds.size
        typedInk = Settings.ink; let letters = NSColor(cgColor: typedInk.contrast)!
        f.font = OverlayRenderer.textFont(size); f.textColor = letters; f.isBordered = false; f.focusRingType = .none
        f.drawsBackground = true; f.backgroundColor = NSColor(cgColor: typedInk.cg)!
        f.wantsLayer = true; f.layer?.cornerRadius = 6; f.delegate = self
        f.placeholderAttributedString = NSAttributedString(string: "Type here", attributes: [.font: f.font!, .foregroundColor: letters.withAlphaComponent(0.6)])
        addSubview(f); field = f; typedFrom = CACurrentMediaTime()
        f.sizeToFit()
        typedAt = CGPoint(x: min(max(p.x, 0), max(0, bounds.width - f.frame.width - 8)), y: min(max(p.y - f.frame.height / 2, 0), max(0, bounds.height - f.frame.height - 8)))
        f.setFrameOrigin(typedAt)
        window?.makeFirstResponder(f)
    }
    func controlTextDidChange(_ n: Notification) {
        guard let f = field else { return }
        f.sizeToFit(); f.setFrameSize(CGSize(width: min(f.frame.width + 12, bounds.width - f.frame.minX), height: f.frame.height))
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.cancelOperation(_:)) { drop(); return true }
        if s == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        return false
    }
    func controlTextDidEndEditing(_ n: Notification) { commitText() }
    private func drop() { guard let f = field else { return }; field = nil; f.delegate = nil; f.removeFromSuperview(); window?.makeFirstResponder(self) }
    func commitText() {
        guard let f = field else { return }
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        drop()
        guard !s.isEmpty else { return }
        let p = Geometry.normalize(typedAt, in: bounds)
        finished(Stroke(kind: .text, points: [p, p], times: [typedFrom, CACurrentMediaTime()], text: s, color: typedInk))
    }

    // MARK: Drawing. Redraws only while something moves or fades.

    private func run() {
        needsDisplay = true
        guard link == nil else { return }
        link = displayLink(target: self, selector: #selector(step)); link?.add(to: .main, forMode: .common)
    }
    func stop() { link?.invalidate(); link = nil }
    @objc private func step() {
        let now = CACurrentMediaTime()
        fading.removeAll { $0.end <= now }
        needsDisplay = true
        if fading.isEmpty, !isDrawing { stop() }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Nearly invisible, but enough for the window server to send us the mouse.
        if armed { ctx.setFillColor(CGColor(gray: 0, alpha: 0.01)); ctx.fill(bounds) }
        // Typed text shows at once here; only the video types it out.
        let now = CACurrentMediaTime()
        OverlayRenderer.draw(strokes: kept + fading + (current().map { [$0] } ?? []), clicks: [], at: now, in: ctx, size: bounds.size)
    }
    #if DEBUG
    /// Uses a tool the way a person would, with events sent only to this view.
    @MainActor func play(_ k: Stroke.Kind, from a: CGPoint, to b: CGPoint, text: String = "") async {
        func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: convert(CGPoint(x: p.x * bounds.width, y: p.y * bounds.height), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        mouseDown(with: e(.leftMouseDown, a))
        if k == .text { try? await Task.sleep(for: .milliseconds(300)); field?.stringValue = text; commitText(); return }
        for i in 1...10 { try? await Task.sleep(for: .milliseconds(20)); mouseDragged(with: e(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 10, y: a.y + (b.y - a.y) * CGFloat(i) / 10))) }
        mouseUp(with: e(.leftMouseUp, b))
    }
    #endif
}
