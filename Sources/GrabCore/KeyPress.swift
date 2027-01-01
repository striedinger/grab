import Foundation

/// A shortcut pressed while recording, such as ⇧⌘K. What is typed is never kept.
public struct KeyPress: Codable, Equatable, Sendable {
    public var text: String, time: Double
    public init(_ text: String, at time: Double) { self.text = text; self.time = time }
    public static let shown = 1.6

    /// What to show when: each until the next, and repeats counted.
    static func shows(_ keys: [KeyPress]) -> [TranscriptTools.Caption] {
        var out: [TranscriptTools.Caption] = [], last: (String, Int)?
        for k in keys.sorted(by: { $0.time < $1.time }) {
            var n = 1
            if let l = last, let c = out.last, k.time < c.span.end { if l.0 == k.text { n = l.1 + 1 }; out[out.count - 1].span.end = k.time }
            last = (k.text, n)
            out.append(.init(text: n > 1 ? "\(k.text) ×\(n)" : k.text, span: Span(k.time, k.time + shown)))
        }
        return out
    }
    /// One key cap each: ⇧, ⌘, K.
    static func caps(_ s: String) -> [String] {
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init), mods = parts[0].prefix { "⌃⌥⇧⌘".contains($0) }
        return mods.map(String.init) + [String(parts[0].dropFirst(mods.count))].filter { !$0.isEmpty } + parts.dropFirst()
    }
    static func image(_ s: String, size: CGSize, raised: Bool) -> CIImage? {
        let (box, draw) = design(s, size: size, raised: raised)
        return OverlayRenderer.image(rect: box, size: size, draw)
    }
    /// The same for the screen: the picture and where it goes in a video this large, from its top left.
    public static func picture(_ s: String, size: CGSize) -> (image: CGImage, box: CGRect)? {
        let (box, draw) = design(s, size: size, raised: false)
        return OverlayRenderer.picture(rect: box, draw).map { ($0, box) }
    }
    private static func design(_ s: String, size: CGSize, raised: Bool) -> (CGRect, (CGContext) -> Void) {
        let h = max(26, (min(size.height, size.width) * 0.075).rounded()), gap = (h * 0.14).rounded(), font = PlatformFont.systemFont(ofSize: h * 0.5, weight: .semibold)
        let caps = caps(s).map { c -> (NSAttributedString, CGFloat, Bool) in
            let t = NSAttributedString(string: c, attributes: [.font: font, .foregroundColor: PlatformColor.white]), count = c.hasPrefix("×")
            return (t, count ? t.size().width + gap : max(h, (t.size().width + h * 0.5).rounded()), count)
        }
        let w = caps.reduce(0) { $0 + $1.1 } + gap * CGFloat(caps.count + 1)
        let box = CGRect(x: (size.width - w) / 2, y: size.height * (raised ? 0.84 : 0.95) - h - gap * 2, width: w, height: h + gap * 2).integral
        return (box, { ctx in
            ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.8)); ctx.addPath(CGPath(roundedRect: box, cornerWidth: h * 0.32, cornerHeight: h * 0.32, transform: nil)); ctx.fillPath()
            drawingText(in: ctx) {
            var x = box.minX + gap
            for (t, cw, count) in caps {
                if !count { ctx.setFillColor(CGColor(gray: 1, alpha: 0.2)); ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: box.minY + gap, width: cw, height: h), cornerWidth: h * 0.22, cornerHeight: h * 0.22, transform: nil)); ctx.fillPath() }
                let z = t.size(); t.draw(at: CGPoint(x: x + (cw - z.width) / 2, y: box.midY - z.height / 2)); x += cw + gap
            }
            }
        })
    }
}
