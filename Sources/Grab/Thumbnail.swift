import AppKit
import Combine
import GrabCore
import SwiftUI

/// The picture itself, like the one macOS shows. Text only appears when there is something to say.
struct ThumbnailFace: View {
    @ObservedObject var m: StripModel
    let size: CGSize
    static let radius: CGFloat = 10, pill = CGSize(width: 92, height: 30), pillInset: CGFloat = 8
    var body: some View {
        ZStack {
            if let t = m.thumbnail { Image(nsImage: t).resizable().interpolation(.high).aspectRatio(contentMode: .fill).frame(width: size.width, height: size.height) } else { Rectangle().fill(.regularMaterial) }
            if m.isVideo, m.progress == nil {
                Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(.white).frame(width: 42, height: 42).background(.black.opacity(0.45), in: .circle)
            }
            if let p = m.progress, m.showsProgress {
                Rectangle().fill(.black.opacity(0.5))
                VStack(spacing: 10) {
                    if m.isVideo { ProgressView(value: p).tint(.white).frame(width: size.width * 0.6) } else { ProgressView().controlSize(.small) }
                    Text(m.title).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center)
                }.foregroundStyle(.white).padding(10).environment(\.colorScheme, .dark)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: Self.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(.white.opacity(0.55), lineWidth: 1) }
        .overlay(alignment: .bottom) {
            if m.progress == nil {
                if m.secrets > 0 {
                    Label("Blur", systemImage: "eye.slash.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                        .frame(width: Self.pill.width, height: Self.pill.height).background(.white.opacity(0.94), in: .capsule).shadow(color: .black.opacity(0.25), radius: 3, y: 1).padding(.bottom, Self.pillInset)
                } else if let n = m.note {
                    Text(n).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 26).glassEffect(.regular, in: .capsule).padding(.bottom, Self.pillInset)
                }
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 9, y: 4)
        .offset(x: m.shift)
    }
}

/// Click to edit, drag it anywhere (or to the Trash), swipe it right to put it away.
final class ThumbnailView: NSView, NSDraggingSource {
    static let edge: CGFloat = 16, shade: CGFloat = 24
    private let m: StripModel
    private(set) var size = CGSize.zero
    private var host: ClickThroughHost<ThumbnailFace>?, watch: Set<AnyCancellable> = []
    private var down: CGPoint?, swiping = false
    /// Slides away when true, or just goes.
    var onClose: (Bool) -> Void = { _ in }
    var onResize: () -> Void = {}
    /// Replaced by the capture check, which must not take over the real mouse.
    lazy var lift: (NSEvent) -> Void = { [weak self] in self?.beginDrag($0) }

    init(_ m: StripModel) {
        self.m = m
        super.init(frame: .zero)
        layoutFace(m.thumbnail)
        m.$thumbnail.dropFirst().sink { [weak self] in self?.layoutFace($0); self?.onResize() }.store(in: &watch)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true); setAccessibilityRole(.button)
        setAccessibilityLabel(m.isVideo ? "New recording" : "New screenshot"); setAccessibilityHelp("Click to edit. Drag to share or to the Trash.")
    }
    required init?(coder: NSCoder) { fatalError() }

    static func fit(_ i: CGSize?) -> CGSize {
        guard let i, i.width > 0, i.height > 0 else { return CGSize(width: 200, height: 125) }
        let k = min(200 / i.width, 150 / i.height)
        // Very long or thin captures are cropped rather than shown as a sliver.
        return CGSize(width: max(110, (i.width * k).rounded()), height: max(66, (i.height * k).rounded()))
    }
    private func layoutFace(_ i: NSImage?) {
        size = Self.fit(i?.size)
        setFrameSize(CGSize(width: size.width + Self.shade + Self.edge, height: size.height + Self.shade + Self.edge))
        let h = ClickThroughHost(rootView: ThumbnailFace(m: m, size: size))
        h.sizingOptions = []; h.frame = picture; h.clipsToBounds = false
        host?.removeFromSuperview(); addSubview(h); host = h
    }
    /// Where the picture sits in this view.
    var picture: CGRect { CGRect(origin: CGPoint(x: Self.shade, y: Self.edge), size: size) }
    var pill: CGRect { CGRect(x: picture.midX - ThumbnailFace.pill.width / 2, y: picture.minY + ThumbnailFace.pillInset, width: ThumbnailFace.pill.width, height: ThumbnailFace.pill.height) }

    override func hitTest(_ p: NSPoint) -> NSView? { picture.contains(convert(p, from: superview)) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with e: NSEvent) { m.hovering = true }
    override func mouseExited(with e: NSEvent) { m.hovering = false }
    override func accessibilityPerformPress() -> Bool { guard m.progress == nil else { return false }; m.onEdit(); return true }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var a = [NSAccessibilityCustomAction(name: "Close") { [weak self] in self?.onClose(true); return true }]
        if m.progress == nil {
            if m.secrets > 0 { a.append(NSAccessibilityCustomAction(name: "Blur private info") { [m] in m.onRedact(); return true }) }
            a.append(NSAccessibilityCustomAction(name: "Move to Trash") { [m] in m.onTrash(); return true })
        }
        return a
    }

    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) { rightMouseDown(with: e); return }
        down = convert(e.locationInWindow, from: nil); swiping = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard let s = down else { return }
        let p = convert(e.locationInWindow, from: nil), dx = p.x - s.x, dy = p.y - s.y
        guard swiping || hypot(dx, dy) > 4 else { return }
        // Straight to the right puts it away. Any other direction picks it up,
        // also when a swipe turns out to be on its way somewhere else.
        if dx > 0, abs(dy) < max(12, dx * 0.5) || m.progress != nil { swiping = true; m.shift = dx; return }
        guard m.progress == nil else { m.shift = 0; return }
        down = nil; swiping = false
        lift(e)
    }
    override func mouseUp(with e: NSEvent) {
        guard let s = down else { return }
        down = nil
        if swiping { swiping = false; settle(); return }
        guard m.progress == nil else { return }
        if m.secrets > 0, pill.contains(s) { m.onRedact() } else { m.onEdit() }
    }
    override func scrollWheel(with e: NSEvent) {
        guard e.hasPreciseScrollingDeltas, e.momentumPhase == [] else { return }
        // Follows the fingers whichever way scrolling is set up.
        if e.phase == .began { m.shift = 0 }
        m.shift = max(0, m.shift + (e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX))
        if e.phase == .ended || e.phase == .cancelled { settle() }
    }
    private func settle() {
        if m.shift > 45 { onClose(true) } else { withAnimation(.spring(duration: 0.3)) { m.shift = 0 } }
    }

    // MARK: Dragging out

    private func beginDrag(_ e: NSEvent) {
        guard let u = m.url(), FileManager.default.fileExists(atPath: u.path) else { return }
        let i = NSDraggingItem(pasteboardWriter: u as NSURL)
        i.setDraggingFrame(picture, contents: dragImage())
        m.shift = 0; m.handedOff = true; m.dragging = true
        let s = beginDraggingSession(with: [i], event: e, source: self)
        s.animatesToStartingPositionsOnCancelOrFail = true
        window?.alphaValue = 0   // it is in your hand now
    }
    private func dragImage() -> NSImage {
        let t = m.thumbnail, size = size
        return NSImage(size: size, flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: ThumbnailFace.radius, yRadius: ThumbnailFace.radius).addClip()
            NSColor.windowBackgroundColor.setFill(); r.fill()
            if let t, t.size.width > 0 {
                let k = max(r.width / t.size.width, r.height / t.size.height), w = t.size.width * k, h = t.size.height * k
                t.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
    }
    /// Copy only: dropping it in Finder must not take the file away from Captures.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .delete] }
    func ignoreModifierKeys(for s: NSDraggingSession) -> Bool { true }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) { dropped(o) }
    func dropped(_ o: NSDragOperation) {
        m.dragging = false; m.hovering = false
        if o.contains(.delete) { onClose(false); m.onTrash() } else if o == [] {
            m.handedOff = false; window?.alphaValue = 1
        } else {
            onClose(false)
            // Whoever took it may have moved the file itself, as Finder does; then it leaves Captures too.
            guard let u = m.url() else { return }
            Task { @MainActor [m] in
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !FileManager.default.fileExists(atPath: u.path) { m.onTrash(); return }
                }
            }
        }
    }

    // MARK: Right-click

    override func rightMouseDown(with e: NSEvent) {
        let menu = NSMenu()
        func add(_ t: String, _ icon: String, _ f: @escaping () -> Void) {
            let i = ActionItem(title: t, action: #selector(ActionItem.run), keyEquivalent: ""); i.act = f; i.target = i
            i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil); menu.addItem(i)
        }
        if m.progress == nil {
            add("Edit", "pencil") { [m] in m.onEdit() }
            if m.secrets > 0 { add("Blur Private Info", "eye.slash") { [m] in m.onRedact() } }
            if !m.isVideo { add("Pin to Screen", "pin") { [weak self, m] in self?.onClose(false); m.onPin() } }
            if !m.isVideo, !m.text.isEmpty { add("Copy Text", "text.viewfinder") { [m] in Clipboard.copy(text: m.text); m.note = "Text copied" } }
            add("Show in Finder", "folder") { [m] in m.handedOff = true; if let u = m.url() { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
            menu.addItem(.separator())
            add("Move to Trash", "trash") { [m] in m.onTrash() }
        }
        add("Close", "xmark") { [weak self] in self?.onClose(true) }
        m.dragging = true
        NSMenu.popUpContextMenu(menu, with: e, for: self)
        m.dragging = false
    }
    private final class ActionItem: NSMenuItem { var act: () -> Void = {}; @objc func run() { act() } }
}

final class Strip {
    private var panel: OverlayPanel?, timer: Timer?, idle = 0.0
    private(set) var model: StripModel?
    private(set) var view: ThumbnailView?
    private static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func show(_ m: StripModel) {
        let replacing = panel != nil
        hide()
        model = m
        let mouse = NSEvent.mouseLocation
        let s = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = s.visibleFrame, t = ThumbnailView(m)
        let p = OverlayPanel(frame: CGRect(origin: CGPoint(x: v.maxX - t.frame.width, y: v.minY), size: t.frame.size), level: .statusBar)
        p.acceptsKey = false
        t.onClose = { [weak self] in self?.hide(sliding: $0) }
        t.onResize = { [weak p, weak t] in
            guard let p, let t else { return }
            p.setFrame(CGRect(origin: CGPoint(x: v.maxX - t.frame.width, y: v.minY), size: t.frame.size), display: true)
        }
        p.contentView = t
        let slide = !replacing && !Self.still
        if slide { m.shift = t.frame.width }
        p.orderFrontRegardless()
        if slide { DispatchQueue.main.async { withAnimation(.spring(duration: 0.4, bounce: 0.12)) { m.shift = 0 } } }
        panel = p; view = t; idle = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            idle = m.hovering || m.dragging || m.progress != nil ? 0 : idle + 0.5
            if idle >= (m.secrets > 0 ? 8 : 5) { hide(sliding: true) }
        }
    }
    func hide(sliding: Bool = false) {
        timer?.invalidate(); timer = nil
        if sliding, let p = panel, let m = model {
            p.ignoresMouseEvents = true
            if Self.still { p.close() } else {
                withAnimation(.easeIn(duration: 0.22)) { m.shift = p.frame.width }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { p.close() }
            }
        } else { panel?.close() }
        panel = nil; model = nil; view = nil
    }
}
