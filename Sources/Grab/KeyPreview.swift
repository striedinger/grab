import AppKit
import GrabCore

/// Shortcuts on screen as they are pressed, looking just as they will in the video.
final class KeyPreview: ObservableObject {
    /// What to show now, with repeats counted.
    @Published private(set) var text: String?
    private var watcher: KeyWatcher?, last = "", count = 0, ends: Timer?
    var onPress: (String) -> Void = { _ in }
    var listening: Bool { watcher != nil }

    func listen(_ on: Bool) {
        guard on != listening else { return }
        if on { watcher = KeyWatcher { [weak self] in self?.pressed($0) } } else { watcher?.stop(); watcher = nil; clear() }
    }
    func pressed(_ s: String) {
        count = text != nil && s == last ? count + 1 : 1; last = s
        text = count > 1 ? "\(s) ×\(count)" : s
        ends?.invalidate()
        ends = Timer.scheduledTimer(withTimeInterval: KeyPress.shown, repeats: false) { [weak self] _ in self?.clear() }
        onPress(s)
    }
    private func clear() { ends?.invalidate(); ends = nil; if text != nil { text = nil } }
}

/// Shows them over the recorded area. Clicks go through it, and the video draws its own.
final class KeyPanel {
    private let panel = OverlayPanel(frame: .zero, level: .statusBar), layer = CALayer()
    /// The controls, in case they are in the way.
    var avoid: () -> CGRect? = { nil }
    init() {
        panel.acceptsKey = false; panel.ignoresMouseEvents = true
        let v = NSView(); v.wantsLayer = true; v.layer = CALayer(); v.layer!.addSublayer(layer); panel.contentView = v
        panel.contentView!.setAccessibilityElement(false)
    }
    /// `area` has a top-left origin.
    func show(_ s: String?, over area: CGRect) {
        let r = Geometry.flip(area, primaryHeight: Capturer.primaryHeight)
        let k = (NSScreen.screens.first { $0.frame.intersects(r) } ?? NSScreen.screens[0]).backingScaleFactor
        guard let s, let (i, b) = KeyPress.picture(s, size: CGSize(width: area.width * k, height: area.height * k)) else { panel.orderOut(nil); return }
        var f = CGRect(x: r.minX + b.minX / k, y: r.maxY - b.maxY / k, width: b.width / k, height: b.height / k)
        if let a = avoid(), a.insetBy(dx: -8, dy: -4).intersects(f) { f.origin.y = a.maxY + 4 }
        panel.setFrame(f, display: false)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.contentsScale = k; layer.frame = CGRect(origin: .zero, size: f.size); layer.contents = i
        CATransaction.commit()
        panel.orderFrontRegardless()
    }
    var visible: Bool { panel.isVisible }
    func close() { panel.close() }
}
