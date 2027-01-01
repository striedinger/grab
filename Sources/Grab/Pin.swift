import AppKit
import GrabCore

/// A screenshot that floats above everything until it is closed. Drag to move, scroll,
/// pinch or pull an edge to resize.
final class Pin: NSPanel {
    let image: CGImage
    private var full = CGSize.zero
    var onClose: () -> Void = {}

    init(_ i: CGImage, on s: NSScreen, offset: CGFloat) {
        image = i
        let k = s.backingScaleFactor, z = CGSize(width: CGFloat(i.width) / k, height: CGFloat(i.height) / k), v = s.visibleFrame
        let fit = min(1, v.width * 0.4 / z.width, v.height * 0.6 / z.height), size = CGSize(width: max(60, z.width * fit), height: max(40, z.height * fit))
        super.init(contentRect: CGRect(x: v.maxX - size.width - 40 - offset, y: v.maxY - size.height - 40 - offset, width: size.width, height: size.height), styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        full = z
        level = .floating; isOpaque = false; backgroundColor = .clear; hasShadow = true
        hidesOnDeactivate = false; isReleasedWhenClosed = false; animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentAspectRatio = size; minSize = CGSize(width: 60, height: 40)
        contentView = PinView(self)
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func close() { super.close(); onClose(); onClose = {} }
    /// Around the pointer, so what you look at stays put.
    func zoom(_ k: CGFloat, at p: CGPoint) {
        let w = min(max(frame.width * k, 80), max(full.width * 2, 80)), r = w / frame.width
        setFrame(CGRect(x: p.x - (p.x - frame.minX) * r, y: p.y - (p.y - frame.minY) * r, width: w, height: frame.height * r), display: true)
    }
    func actualSize() { zoom(full.width / frame.width, at: CGPoint(x: frame.midX, y: frame.midY)) }
}

private final class PinView: NSView {
    private unowned let pin: Pin
    private let picture = CALayer(), shut = NSButton()
    init(_ p: Pin) {
        pin = p
        super.init(frame: CGRect(origin: .zero, size: p.frame.size))
        wantsLayer = true
        picture.contents = p.image; picture.contentsGravity = .resizeAspectFill; picture.minificationFilter = .trilinear
        picture.cornerRadius = 10; picture.cornerCurve = .continuous; picture.masksToBounds = true
        picture.borderWidth = 1; picture.borderColor = CGColor(gray: 0.5, alpha: 0.35)
        layer!.addSublayer(picture)
        shut.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")?.withSymbolConfiguration(.init(pointSize: 20, weight: .medium).applying(.init(paletteColors: [.white, NSColor(white: 0.15, alpha: 0.75)])))
        shut.isBordered = false; shut.target = self; shut.action = #selector(shutIt); shut.isHidden = true
        addSubview(shut)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("Pinned screenshot"); toolTip = "Drag to move. Scroll to resize. Right-click for more."
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true); picture.frame = bounds; CATransaction.commit()
        shut.frame = CGRect(x: 6, y: bounds.maxY - 32, width: 26, height: 26)
    }
    @objc private func shutIt() { pin.close() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with e: NSEvent) { shut.isHidden = false }
    override func mouseExited(with e: NSEvent) { shut.isHidden = true }
    override func mouseDown(with e: NSEvent) { if e.modifierFlags.contains(.control) { rightMouseDown(with: e) } else { pin.makeKey(); pin.performDrag(with: e) } }
    override func scrollWheel(with e: NSEvent) { pin.zoom(1 + max(-0.2, min(0.2, e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.004 : 0.04))), at: NSEvent.mouseLocation) }
    override func magnify(with e: NSEvent) { pin.zoom(1 + e.magnification, at: NSEvent.mouseLocation) }
    override func rightMouseDown(with e: NSEvent) {
        let m = NSMenu()
        for (t, icon, a) in [("Copy", "doc.on.doc", #selector(copyIt)), ("Actual Size", "1.magnifyingglass", #selector(actual)), (pin.alphaValue < 1 ? "Make Solid" : "See Through", "circle.lefthalf.filled", #selector(fade)), ("Close", "xmark", #selector(shutIt))] as [(String, String, Selector)] {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil); m.addItem(i)
        }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    @objc private func copyIt() { if let d = NSBitmapImageRep(cgImage: pin.image).representation(using: .png, properties: [:]) { Clipboard.copy(png: d) } }
    @objc private func actual() { pin.actualSize() }
    @objc private func fade() { pin.alphaValue = pin.alphaValue < 1 ? 1 : 0.6 }
}
