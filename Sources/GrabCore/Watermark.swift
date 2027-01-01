import Foundation
import CoreImage

/// Your logo, some text, or both: repeated across the whole picture, or in one spot.
public struct Watermark: @unchecked Sendable {
    public enum Place: String, CaseIterable, Sendable { case everywhere, bottomRight, bottomLeft, topRight, topLeft, center
        public var title: String { switch self { case .bottomRight: "Bottom right"; case .bottomLeft: "Bottom left"; case .topRight: "Top right"; case .topLeft: "Top left"; case .center: "Center"; case .everywhere: "Across everything" } }
    }
    public enum Size: String, CaseIterable, Sendable { case small, medium, large
        public var title: String { rawValue.capitalized }
        var share: CGFloat { switch self { case .small: 0.024; case .medium: 0.032; case .large: 0.055 } }
    }
    public var text: String, logo: CGImage?, place: Place, size: Size, strength: Double
    public init?(text: String, logo: CGImage?, place: Place = .everywhere, size: Size = .medium, strength: Double = 0.7) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines); self.logo = logo
        self.place = place; self.size = size; self.strength = strength
        if self.text.isEmpty && logo == nil { return nil }
    }

    /// `ctx` has a top-left origin and covers `size`.
    public func draw(in ctx: CGContext, size full: CGSize, beside stamp: Stamp? = nil) {
        let h = max(12, min(full.width, full.height) * size.share), gap = h * 0.45, margin = h * 0.9
        let str = NSAttributedString(string: text, attributes: [.font: PlatformFont.systemFont(ofSize: h, weight: .semibold), .foregroundColor: PlatformColor.white])
        // A thin dark edge keeps white letters crisp on light and dark content alike.
        let edge = NSMutableAttributedString(attributedString: str)
        edge.addAttributes([.strokeWidth: 9, .strokeColor: PlatformColor(white: 0.12, alpha: 0.75)], range: NSRange(location: 0, length: edge.length))
        let ts = text.isEmpty ? .zero : str.size()
        let lh = h * 1.5, lw = logo.map { min(lh * CGFloat($0.width) / CGFloat($0.height), lh * 6) } ?? 0
        let total = lw + ts.width + (lw > 0 && ts.width > 0 ? gap : 0), line = max(ts.height, logo == nil ? 0 : lh)
        func one() {
            if let l = logo { Annotation.drawUpright(l, in: CGRect(x: 0, y: (line - lh) / 2, width: lw, height: lh), ctx) }
            guard !text.isEmpty else { return }
            drawingText(in: ctx) {
            let at = CGPoint(x: lw > 0 ? lw + gap : 0, y: (line - ts.height) / 2)
            edge.draw(at: at); str.draw(at: at)
            }
        }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setShadow(offset: .zero, blur: h * 0.08 * ctx.shadowScale, color: CGColor(gray: 0, alpha: 0.35))
        if place == .everywhere {
            // Close, slanted rows leave no clean part to crop to. Each mark is a little off in place,
            // angle and size, as an exact repeat is easy to work out and subtract. The same picture
            // size always gets the same layout, so previews, exports and video frames agree.
            ctx.setAlpha(strength * 0.42)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.translateBy(x: full.width / 2, y: full.height / 2); ctx.rotate(by: -.pi / 7)
            let dx = total + h * 1.8, dy = line + h * 2.2, reach = hypot(full.width, full.height) / 2 + dx
            var y = -reach, row = 0, seed = UInt64(full.width) &* 73_856_093 ^ UInt64(full.height) &* 19_349_663 | 1
            func off(_ by: CGFloat) -> CGFloat {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                return (CGFloat(seed % 2001) / 1000 - 1) * by
            }
            while y < reach {
                var x = -reach + (row % 2 == 0 ? 0 : dx / 2)
                while x < reach { 
                    ctx.saveGState()
                    ctx.translateBy(x: x + total / 2 + off(h * 0.5), y: y + line / 2 + off(h * 0.4))
                    ctx.rotate(by: off(0.07)); let k = 1 + off(0.1); ctx.scaleBy(x: k, y: k)
                    ctx.translateBy(x: -total / 2, y: -line / 2)
                    one(); ctx.restoreGState(); x += dx
                }
                y += dy; row += 1
            }
            ctx.endTransparencyLayer()
            return
        }
        // Shrink to fit small captures rather than running off the edge.
        let k = min(1, max(0.1, (full.width - margin) / max(total, 1))), w = total * k, t = line * k, m = margin * k
        let left = place == .bottomLeft || place == .topLeft, top = place == .topLeft || place == .topRight
        let at = place == .center ? CGPoint(x: (full.width - w) / 2, y: (full.height - t) / 2) : CGPoint(x: left ? m : full.width - m - w, y: top ? m : full.height - m - t)
        // Two things in one corner go one above the other.
        if let s = stamp, s.corner.rawValue == place.rawValue { ctx.translateBy(x: 0, y: Stamp.room(full) * (top ? 1 : -1)) }
        ctx.translateBy(x: at.x, y: at.y); ctx.scaleBy(x: k, y: k)
        ctx.setAlpha(strength)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil); one(); ctx.endTransparencyLayer()
    }
    public func apply(to i: CGImage) -> CGImage { Annotation.render(i, [], mark: self) ?? i }
    func overlay(size: CGSize, beside s: Stamp?) -> CIImage? { OverlayRenderer.image(rect: CGRect(origin: .zero, size: size), size: size) { draw(in: $0, size: size, beside: s) } }
}
