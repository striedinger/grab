import Foundation

/// Coordinates are image pixels with a top-left origin.
public struct Annotation: Codable, Identifiable, Equatable, Sendable {
    public enum Tool: String, Codable, CaseIterable, Sendable { case arrow, box, highlight, pen, text, blur, redact, step }
    public var id = UUID()
    public var tool: Tool
    public var points: [CGPoint]
    public var text = "", color = Ink.red
    public init(tool: Tool, points: [CGPoint], text: String = "", color: Ink = .red) { self.color = color; self.tool = tool; self.points = points; self.text = text }

    public var rect: CGRect { Geometry.rect(from: points.first ?? .zero, to: points.last ?? .zero) }

    public static func unit(for size: CGSize) -> CGFloat { max(2, min(size.width, size.height) * 0.004 + 1.5) }
    public static func font(_ u: CGFloat) -> PlatformFont { .systemFont(ofSize: u * 7, weight: .bold) }

    public func draw(in ctx: CGContext, base: CGImage) {
        let u = Self.unit(for: CGSize(width: base.width, height: base.height)), ink = color.cg
        guard let a = points.first, let b = points.last else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.setStrokeColor(ink); ctx.setFillColor(ink); ctx.setLineWidth(u)
        switch tool {
        case .arrow:
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 1 else { return }
            let angle = atan2(b.y - a.y, b.x - a.x), head = min(len, u * 6)
            let neck = CGPoint(x: b.x - cos(angle) * head * 0.8, y: b.y - sin(angle) * head * 0.8)
            ctx.setLineWidth(u * 1.4)
            ctx.move(to: a); ctx.addLine(to: neck); ctx.strokePath()
            ctx.move(to: b)
            for s in [2.65, -2.65] { ctx.addLine(to: CGPoint(x: b.x + cos(angle + s) * head, y: b.y + sin(angle + s) * head)) }
            ctx.closePath(); ctx.fillPath()
        case .box:
            let r = min(u * 1.5, rect.width / 2, rect.height / 2)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)); ctx.strokePath()
        case .highlight:
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(color.highlighter); ctx.fill(rect)
        case .pen:
            ctx.addPath(OverlayRenderer.smoothPath(points)); ctx.strokePath()
        case .text:
            drawingText(in: ctx) {
            NSAttributedString(string: text, attributes: [.font: Self.font(u), .foregroundColor: PlatformColor.from(ink)]).draw(at: a)
            }
        case .step:
            // A numbered dot, where the mouse was let go.
            let r = u * 5.5, dot = CGRect(x: b.x - r, y: b.y - r, width: r * 2, height: r * 2)
            ctx.setShadow(offset: .zero, blur: u * 1.5 * ctx.shadowScale, color: CGColor(gray: 0, alpha: 0.35))
            ctx.setFillColor(color.contrast); ctx.fillEllipse(in: dot)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(ink); ctx.fillEllipse(in: dot.insetBy(dx: u * 0.7, dy: u * 0.7))
            let t = NSAttributedString(string: text, attributes: [.font: PlatformFont.systemFont(ofSize: u * (text.count > 1 ? 5 : 6.2), weight: .bold), .foregroundColor: PlatformColor.from(color.contrast)]), z = t.size()
            drawingText(in: ctx) {
            t.draw(at: CGPoint(x: b.x - z.width / 2, y: b.y - z.height / 2))
            }
        case .redact:
            // Solid, because blurred text can sometimes be reconstructed.
            ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fill(rect)
        case .blur:
            let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
            let cell = max(8, u * 4)
            guard r.width >= 1, r.height >= 1, let crop = base.cropping(to: r),
                  let small = CGContext(data: nil, width: max(1, Int(r.width / cell)), height: max(1, Int(r.height / cell)), bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            small.interpolationQuality = .medium
            small.draw(crop, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
            if let i = small.makeImage() { ctx.interpolationQuality = .none; Self.drawUpright(i, in: r, ctx) }
        }
    }

    public static func drawUpright(_ i: CGImage, in r: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(i, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    public static func render(_ base: CGImage, _ items: [Annotation], crop: CGRect? = nil, mark: Watermark? = nil, stamp: Stamp? = nil) -> CGImage? {
        // The mark belongs in the corner of what is finally shared, so it goes on after cropping.
        if mark != nil || stamp != nil, crop != nil { return render(base, items, crop: crop).flatMap { render($0, [], mark: mark, stamp: stamp) } }
        let full = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        guard let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: base.colorSpace?.model == .rgb ? base.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: full.height); ctx.scaleBy(x: 1, y: -1)
        drawUpright(base, in: full, ctx)
        items.forEach { $0.draw(in: ctx, base: base) }
        mark?.draw(in: ctx, size: full.size, beside: stamp)
        stamp?.draw(in: ctx, size: full.size)
        let out = ctx.makeImage()
        if let c = crop?.integral.intersection(full), c.width >= 1, c.height >= 1 { return out?.cropping(to: c) }
        return out
    }
}
