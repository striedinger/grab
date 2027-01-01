import CoreGraphics
import CoreImage

/// Where your camera picture sat in a recording, and when. Blur leaves exactly that shape
/// alone: you chose to be in the video, but what is right beside you may still be private.
public struct CameraSpot: Codable, Equatable, Sendable {
    /// Normalized, top-left origin.
    public var rect: CGRect
    /// Corner radius as a share of the shorter side; a half makes a circle.
    public var corner: Double
    public var start: Double, end: Double
    public init(rect: CGRect, corner: Double, start: Double, end: Double) { self.rect = rect; self.corner = corner; self.start = start; self.end = end }

    /// The video can lag a little behind, so while the picture is being moved nothing is spared.
    public static let settle = 0.2
    func holds(_ t: Double) -> Bool { t >= start + Self.settle && t <= end - Self.settle }

    /// Leaves out the face and picture found in the camera itself. Text and larger pictures stay hidden.
    static func spare(_ hits: [Privacy.Hit], in r: CGRect?) -> [Privacy.Hit] {
        guard let r else { return hits }
        return hits.filter { h in
            guard h.key == "face" || h.key == "media" else { return true }
            let i = h.rect.intersection(r)
            return i.isNull || i.width * i.height < 0.6 * h.rect.width * h.rect.height
        }
    }

    /// White inside the shape, in Core Image's coordinates. A pixel smaller, so nothing beside it shows.
    func mask(_ size: CGSize) -> CIImage? {
        let r = CGRect(x: rect.minX * size.width, y: (1 - rect.maxY) * size.height, width: rect.width * size.width, height: rect.height * size.height)
        let box = r.integral.intersection(CGRect(origin: .zero, size: size)), inner = r.insetBy(dx: 1.5, dy: 1.5)
        guard !box.isEmpty, inner.width > 2, inner.height > 2,
              let c = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let k = min(corner, 0.5) * min(inner.width, inner.height)
        c.setFillColor(gray: 1, alpha: 1)
        c.addPath(CGPath(roundedRect: inner.offsetBy(dx: -box.minX, dy: -box.minY), cornerWidth: k, cornerHeight: k, transform: nil)); c.fillPath()
        return c.makeImage().map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]).transformed(by: CGAffineTransform(translationX: box.minX, y: box.minY)) }
    }
}
