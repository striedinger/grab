import CoreGraphics

/// The color of a mark.
public struct Ink: Codable, Hashable, Sendable {
    public var rgb: Int
    public init(_ rgb: Int) { self.rgb = rgb & 0xFFFFFF }
    public init(from d: Decoder) throws { self.init(try d.singleValueContainer().decode(Int.self)) }
    public func encode(to e: Encoder) throws { var c = e.singleValueContainer(); try c.encode(rgb) }

    public static let red = Ink(0xFF453B), marker = Ink(0xFFE640)
    public static let all: [(String, Ink)] = [("Red", red), ("Orange", Ink(0xFF9500)), ("Yellow", marker), ("Green", Ink(0x28B84C)),
                                              ("Blue", Ink(0x0A7AFF)), ("Purple", Ink(0xAF52DE)), ("Black", Ink(0x1A1A1A)), ("White", Ink(0xFFFFFF))]

    private var parts: (CGFloat, CGFloat, CGFloat) { (CGFloat(rgb >> 16) / 255, CGFloat(rgb >> 8 & 255) / 255, CGFloat(rgb & 255) / 255) }
    public var cg: CGColor { let (r, g, b) = parts; return CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    /// Bright colors get dark letters and edges, the others white.
    public var isLight: Bool { let (r, g, b) = parts; return 0.299 * r + 0.587 * g + 0.114 * b > 0.7 }
    public var contrast: CGColor { CGColor(gray: isLight ? 0.1 : 1, alpha: 1) }
    /// See-through enough that text under a highlighter stays readable, even in black.
    var highlighter: CGColor { let (r, g, b) = parts; func l(_ v: CGFloat) -> CGFloat { v * 0.6 + 0.4 }; return CGColor(srgbRed: l(r), green: l(g), blue: l(b), alpha: 0.9) }
}
