import CoreGraphics

/// AppKit uses a bottom-left origin, CoreGraphics/ScreenCaptureKit a top-left one.
/// Both are anchored to the primary display, so one height converts either way.
public enum Geometry {
    public static func flip(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    public static func flip(_ p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }
    /// Position of `p` inside `r` as 0...1 on each axis (may fall outside when p is outside r).
    public static func normalize(_ p: CGPoint, in r: CGRect) -> CGPoint {
        guard r.width > 0, r.height > 0 else { return .zero }
        return CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)
    }
    public static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    /// Pixel size for a capture: even numbers (encoders require it), limited on the long edge.
    public static func pixelSize(points: CGSize, scale: CGFloat, maxEdge: CGFloat = 4096) -> (Int, Int) {
        var w = points.width * scale, h = points.height * scale
        let k = min(1, maxEdge / max(w, h, 1))
        w *= k; h *= k
        return (max(2, Int(w.rounded()) & ~1), max(2, Int(h.rounded()) & ~1))
    }
}
