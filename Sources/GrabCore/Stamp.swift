import Foundation
import CoreImage

/// The date and time in a corner. On a video it runs like a clock.
public struct Stamp: Equatable, Sendable {
    public enum Corner: String, CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight
        public var title: String { switch self { case .topLeft: "Top left"; case .topRight: "Top right"; case .bottomLeft: "Bottom left"; case .bottomRight: "Bottom right" } }
        public var isTop: Bool { self == .topLeft || self == .topRight }
        public var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    }
    public enum Style: String, CaseIterable, Sendable { case both, date, time
        public var title: String { switch self { case .both: "Date and time"; case .date: "Date"; case .time: "Time" } }
    }
    public var corner: Corner, style: Style, date: Date, seconds = false
    public init(corner: Corner = .bottomRight, style: Style = .both, date: Date) { self.corner = corner; self.style = style; self.date = date }

    /// The same clock running from the start of a recording.
    func running(from d: Date) -> Stamp { var s = self; s.date = d; s.seconds = true; return s }
    func later(by t: Double) -> Stamp { var s = self; s.date = date.addingTimeInterval(max(0, t)); return s }

    /// Written the way this Mac writes dates.
    public var text: String {
        let d = date.formatted(date: .abbreviated, time: .omitted), t = date.formatted(date: .omitted, time: seconds ? .standard : .shortened)
        switch style { case .both: return "\(d)  \(t)"; case .date: return d; case .time: return t }
    }

    private static func unit(_ z: CGSize) -> CGFloat { max(11, min(z.width, z.height) * 0.027) }
    /// How much of the corner it takes, for whatever else goes there.
    static func room(_ z: CGSize) -> CGFloat { unit(z) * 2.6 }

    /// Where it goes in a picture of `size`, from the top left.
    public func box(in size: CGSize) -> CGRect { layout(size).1 }
    private func layout(_ size: CGSize) -> (NSAttributedString, CGRect, CGFloat) {
        let h = Self.unit(size), s = NSAttributedString(string: text, attributes: [.font: PlatformFont.monospacedDigitSystemFont(ofSize: h, weight: .semibold), .foregroundColor: PlatformColor.white])
        let z = s.size(), w = z.width + h * 1.3, t = h * 1.8, m = h * 0.8
        // Shrinks on small captures rather than running off the edge.
        let k = min(1, max(0.1, (size.width - m) / w))
        return (s, CGRect(x: corner.isLeft ? m * k : size.width - (m + w) * k, y: corner.isTop ? m * k : size.height - (m + t) * k, width: w * k, height: t * k), k)
    }
    /// `ctx` has a top-left origin and covers `size`.
    public func draw(in ctx: CGContext, size: CGSize) {
        let (s, box, k) = layout(size), z = s.size()
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.72)); ctx.addPath(CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil)); ctx.fillPath()
        ctx.translateBy(x: box.midX, y: box.midY); ctx.scaleBy(x: k, y: k)
        drawingText(in: ctx) {
        s.draw(at: CGPoint(x: -z.width / 2, y: -z.height / 2))
        }
    }
    func overlay(size: CGSize) -> CIImage? {
        let b = box(in: size).insetBy(dx: -2, dy: -2).integral.intersection(CGRect(origin: .zero, size: size))
        return OverlayRenderer.image(rect: b, size: size) { draw(in: $0, size: size) }
    }
}
