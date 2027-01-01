import AppKit
import GrabCore

/// Shows which part of the screen is being recorded: a line just outside it, and everything
/// else slightly dimmed. Clicks pass through, and it is never part of the video.
final class RecordingFrame {
    private let panel: OverlayPanel

    /// Nil when the whole screen is recorded, as there is nothing to point out.
    /// `area` is global with a top-left origin, like every target.
    init?(around area: CGRect, display: CGDirectDisplayID, color: NSColor = .systemRed) {
        guard let s = NSScreen.screens.first(where: { $0.displayID == display }) else { return nil }
        let r = Geometry.flip(area, primaryHeight: Capturer.primaryHeight).offsetBy(dx: -s.frame.minX, dy: -s.frame.minY)
        let all = CGRect(origin: .zero, size: s.frame.size)
        guard !r.insetBy(dx: -1, dy: -1).contains(all) else { return nil }
        // Below the drawing sheet and the recording controls.
        panel = OverlayPanel(frame: s.frame, level: .floating)
        panel.acceptsKey = false; panel.ignoresMouseEvents = true
        let v = NSView(frame: all), dim = CAShapeLayer(), line = CAShapeLayer(), hole = CGMutablePath()
        v.wantsLayer = true
        hole.addRect(all); hole.addRect(r)
        dim.path = hole; dim.fillRule = .evenOdd; dim.fillColor = CGColor(gray: 0, alpha: 0.28)
        // Outside the area, so it covers nothing you are showing; pulled in at the screen's edge.
        line.path = CGPath(rect: r.insetBy(dx: -1, dy: -1).intersection(all.insetBy(dx: 1, dy: 1)), transform: nil)
        line.fillColor = nil; line.lineWidth = 2; line.strokeColor = color.cgColor
        v.layer!.addSublayer(dim); v.layer!.addSublayer(line)
        panel.contentView = v
        panel.orderFrontRegardless()
    }
    func close() { panel.close() }
    #if DEBUG
    var window: NSWindow { panel }
    #endif
}
