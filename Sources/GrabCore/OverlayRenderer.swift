import Foundation
import CoreImage

/// Draws highlights, clicks and captions. The live canvas and the exporter share
/// this code, so what you see while recording is what ends up in the file.
public enum OverlayRenderer {
    public static let ink = Ink.red.cg
    /// Blends the way the screen does, so see-through things look the same in the video as they did live.
    static func context() -> CIContext { CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.itur_709)!]) }

    static func lineWidth(_ size: CGSize) -> CGFloat { max(3, min(size.width, size.height) * 0.006) }

    /// `ctx` must have a top-left origin and cover `size`.
    public static func draw(strokes: [Stroke], clicks: [Click], at t: Double, in ctx: CGContext, size: CGSize) {
        let lw = lineWidth(size)
        func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        ctx.setLineCap(.round); ctx.setLineJoin(.round)

        for c in clicks where t >= c.time && t < c.time + Click.duration {
            let k = (t - c.time) / Click.duration
            let r = lw * (3 + 5 * k), p = px(c.point)
            ctx.setStrokeColor(ink.copy(alpha: 0.9 * (1 - k))!)
            ctx.setLineWidth(lw * 0.8)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        // One dimmed sheet with a hole for each spotlight, underneath everything else.
        let lit = strokes.filter { $0.kind == .spotlight && $0.opacity(at: t) > 0 && $0.points.count > 1 }
        if let a = lit.map({ $0.opacity(at: t) }).max() {
            ctx.saveGState(); ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.55 * a)); ctx.fill(CGRect(origin: .zero, size: size))
            ctx.setBlendMode(.clear)
            for s in lit {
                let r = Geometry.rect(from: px(s.points[0]), to: px(s.points[max(1, s.times.prefix { $0 <= t }.count) - 1])), k = min(lw * 3, r.width / 2, r.height / 2)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)); ctx.fillPath()
            }
            ctx.endTransparencyLayer(); ctx.restoreGState()
        }
        for s in strokes {
            let a = s.opacity(at: t)
            guard a > 0, let first = s.points.first else { continue }
            let n = max(1, s.times.prefix { $0 <= t }.count)
            let ink = s.ink.cg
            ctx.setStrokeColor(ink.copy(alpha: a)!)
            ctx.setFillColor(ink.copy(alpha: 0.12 * a)!)
            ctx.setLineWidth(lw)
            switch s.kind {
            case .pulse:
                let p = px(first), r = lw * 5
                let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
                ctx.fillEllipse(in: rect); ctx.strokeEllipse(in: rect)
            case .box:
                let r = Geometry.rect(from: px(first), to: px(s.points[min(n, s.points.count) - 1]))
                guard max(r.width, r.height) > lw else { break }   // only just begun
                let radius = min(lw * 2, r.width / 2, r.height / 2)
                let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
                ctx.addPath(path); ctx.fillPath()
                ctx.addPath(path); ctx.strokePath()
            case .arrow: arrow(from: px(first), to: px(s.points[min(n, s.points.count) - 1]), lw, a, s.ink, ctx)
            case .spotlight: break
            case .text: text(s, at: t, a, ctx, size)
            case .freehand:
                ctx.addPath(smoothPath(s.points.prefix(n).map(px))); ctx.strokePath()
            }
        }
    }

    /// Tapered, with a contrasting edge so it stands out on anything.
    private static func arrow(from a: CGPoint, to b: CGPoint, _ lw: CGFloat, _ alpha: Double, _ color: Ink, _ ctx: CGContext) {
        let ink = color.cg, len = hypot(b.x - a.x, b.y - a.y)
        guard len > lw * 2 else { return }
        let u = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len), head = min(len * 0.6, lw * 6), wide = head * 0.62, neck = lw * 1.1
        func p(_ along: CGFloat, _ side: CGFloat) -> CGPoint { CGPoint(x: b.x - u.x * along - u.y * side, y: b.y - u.y * along + u.x * side) }
        let path = CGMutablePath()
        path.addLines(between: [b, p(head, wide), p(head * 0.82, neck), p(len, lw * 0.35), p(len, -lw * 0.35), p(head * 0.82, -neck), p(head, -wide)]); path.closeSubpath()
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setAlpha(alpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(color.contrast); ctx.setLineWidth(lw * 1.3); ctx.addPath(path); ctx.strokePath()
        ctx.setFillColor(ink); ctx.setStrokeColor(ink); ctx.setLineWidth(lw * 0.4); ctx.addPath(path); ctx.drawPath(using: .fillStroke)
        ctx.endTransparencyLayer()
    }

    public static func textFont(_ size: CGSize) -> PlatformFont { .systemFont(ofSize: max(15, min(size.width, size.height) * 0.04), weight: .semibold) }
    private static func label(_ s: Stroke, _ size: CGSize) -> (NSAttributedString, CGRect, CGFloat) {
        let f = textFont(size), str = NSAttributedString(string: s.text ?? "", attributes: [.font: f, .foregroundColor: PlatformColor.from(s.ink.contrast)]), pad = f.pointSize * 0.4
        let b = str.boundingRect(with: CGSize(width: size.width * 0.7, height: size.height), options: .usesLineFragmentOrigin, context: nil), w = ceil(b.width) + pad * 2, h = ceil(b.height) + pad
        let p = s.points.first ?? .zero
        return (str, CGRect(x: min(p.x * size.width, max(0, size.width - w - 2)), y: min(p.y * size.height, max(0, size.height - h - 2)), width: w, height: h), pad)
    }
    /// Letters on the marker colour. In a video it is typed out, at most a second long.
    private static func text(_ s: Stroke, at t: Double, _ alpha: Double, _ ctx: CGContext, _ size: CGSize) {
        let (full, box, pad) = label(s, size), typing = min(1, max(0.01, (s.times.last ?? 0) - s.start))
        let n = min(full.length, max(1, Int((Double(full.length) * (t - s.start) / typing).rounded(.up))))
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setAlpha(alpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(s.ink.cg); ctx.addPath(CGPath(roundedRect: box, cornerWidth: pad * 0.8, cornerHeight: pad * 0.8, transform: nil)); ctx.fillPath()
        drawingText(in: ctx) {
        // Later letters are laid out but clear, so nothing shifts while it is typed.
        let shown = NSMutableAttributedString(attributedString: full)
        if n < full.length { shown.addAttribute(.foregroundColor, value: PlatformColor.clear, range: NSRange(location: n, length: full.length - n)) }
        shown.draw(with: box.insetBy(dx: pad, dy: pad / 2), options: .usesLineFragmentOrigin, context: nil)
        }
        ctx.endTransparencyLayer()
    }

    public static func smoothPath(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = p.first else { return path }
        path.move(to: first)
        if p.count < 3 { p.dropFirst().forEach { path.addLine(to: $0) }; if p.count == 1 { path.addLine(to: first) }; return path }
        for i in 1..<(p.count - 1) {
            path.addQuadCurve(to: CGPoint(x: (p[i].x + p[i + 1].x) / 2, y: (p[i].y + p[i + 1].y) / 2), control: p[i])
        }
        path.addLine(to: p[p.count - 1])
        return path
    }

    /// Pixel area touched at time t, so a frame only pays for what is on it.
    static func dirtyRect(strokes: [Stroke], clicks: [Click], at t: Double, size: CGSize) -> CGRect {
        var r = CGRect.null
        for s in strokes where s.opacity(at: t) > 0 {
            if s.kind == .spotlight { return CGRect(origin: .zero, size: size) }
            if s.kind == .text { r = r.union(label(s, size).1) }
            for p in s.points { r = r.union(CGRect(x: p.x * size.width, y: p.y * size.height, width: 0.1, height: 0.1)) }
        }
        for c in clicks where t >= c.time && t < c.time + Click.duration {
            r = r.union(CGRect(x: c.point.x * size.width, y: c.point.y * size.height, width: 0.1, height: 0.1))
        }
        guard !r.isNull else { return .null }
        return r.insetBy(dx: -lineWidth(size) * 10, dy: -lineWidth(size) * 10)
            .intersection(CGRect(origin: .zero, size: size)).integral
    }

    /// Bitmap of `rect` (top-left coordinates in a frame of `size`), placed for Core Image.
    static func image(rect: CGRect, size: CGSize, _ body: (CGContext) -> Void) -> CIImage? {
        picture(rect: rect, body).map { CIImage(cgImage: $0).transformed(by: CGAffineTransform(translationX: rect.minX, y: size.height - rect.maxY)) }
    }
    static func picture(rect: CGRect, _ body: (CGContext) -> Void) -> CGImage? {
        guard rect.width >= 1, rect.height >= 1,
              let ctx = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: rect.height); ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        body(ctx)
        return ctx.makeImage()
    }

    static func captionImage(_ text: String, size: CGSize) -> CIImage? {
        let font = PlatformFont.systemFont(ofSize: max(14, size.height * 0.036), weight: .semibold)
        let str = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: PlatformColor.white])
        let box = str.boundingRect(with: CGSize(width: size.width * 0.86, height: size.height), options: [.usesLineFragmentOrigin], context: nil)
        let pad = font.pointSize * 0.5
        let w = ceil(box.width) + pad * 2, h = ceil(box.height) + pad
        let rect = CGRect(x: (size.width - w) / 2, y: size.height * 0.95 - h, width: w, height: h).integral
        return image(rect: rect, size: size) { ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.72))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: pad * 0.7, cornerHeight: pad * 0.7, transform: nil)); ctx.fillPath()
            drawingText(in: ctx) {
            str.draw(with: CGRect(x: rect.minX + pad, y: rect.minY + pad / 2, width: rect.width - pad * 2, height: rect.height), options: [.usesLineFragmentOrigin], context: nil)
            }
        }
    }
}

/// Finds what is hidden at a moment without going through the whole recording, which can have tens of thousands of areas.
final class MaskIndex: @unchecked Sendable {
    let all: [Privacy.Mask]
    var isEmpty: Bool { all.isEmpty }
    private let step = 0.5, from: Double, slots: [[Int32]]
    private init(_ m: [Privacy.Mask]) {
        all = m
        from = m.map(\.start).min() ?? 0
        let to = min(m.map(\.end).max() ?? 0, from + 1e6), n = m.isEmpty ? 0 : Int((to - from) / step) + 1
        var s = [[Int32]](repeating: [], count: n)
        for (i, m) in m.enumerated() where m.end > m.start { for k in min(n - 1, Int((m.start - from) / step))...min(n - 1, Int((m.end - from) / step)) { s[k].append(Int32(i)) } }
        slots = s
    }
    func at(_ t: Double) -> [Int] {
        guard t >= from, !slots.isEmpty, (t - from) / step < Double(slots.count) else { return [] }
        return slots[Int((t - from) / step)].compactMap { let m = all[Int($0)]; return t >= m.start && t < m.end ? Int($0) : nil }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last = MaskIndex([])
    /// The same areas give the same index, as every change in the editor asks again.
    static func of(_ m: [Privacy.Mask]) -> MaskIndex {
        lock.lock(); defer { lock.unlock() }
        if last.all.count != m.count || last.all != m { last = MaskIndex(m) }
        return last
    }
}

/// Applies a recording's layers to one frame. Immutable apart from its caches, and `update` while recording.
public final class FrameRenderer: @unchecked Sendable {
    private(set) var strokes: [Stroke], keys: [TranscriptTools.Caption]
    let clicks: [Click], zoom: ZoomPlan?, captions: [TranscriptTools.Caption], map: TimeMap
    let masks: MaskIndex, mark: Watermark?, stamp: Stamp?, camera: [CameraSpot]
    private var cameraMask: (Int, CGSize, CIImage?)?
    private var markImage: (CGSize, CIImage?)?
    private var hiding: ([Int], CGSize, [Privacy.Cover])?
    private let lock = NSLock()
    private var cached: (String, CGSize, CIImage?)?, keyImage: (String, CGSize, CIImage?)?, stampImage: (String, CGSize, CIImage?)?

    public init(_ r: Recording, mark: Watermark? = nil, stamp: Stamp? = nil) {
        self.stamp = r.hasStamp ? r.startedAt.flatMap { stamp?.running(from: $0) } : nil
        self.mark = r.hasWatermark ? mark : nil
        camera = r.camera ?? []
        strokes = r.showStrokes ? r.strokes : []
        keys = r.showKeys ? KeyPress.shows(r.keys ?? []) : []
        clicks = r.showClicks ? r.clicks : []
        map = r.timeMap
        zoom = r.zoomPlan
        masks = MaskIndex.of(r.isPrivate ? r.masks ?? [] : [])
        captions = r.showCaptions ? r.captions : []
    }

    /// While recording, from the queue that renders.
    func update(strokes s: [Stroke], keys k: [KeyPress]) { strokes = s; keys = KeyPress.shows(k) }

    public func render(_ source: CIImage, outputTime: Double) -> CIImage {
        let t = map.source(at: outputTime), size = source.extent.size
        // First, so that nothing drawn or zoomed later can uncover it.
        let hidden = masks.at(t)
        var img = hidden.isEmpty ? source : Privacy.hide(covers(hidden, size), in: source)
        if !hidden.isEmpty, let n = camera.firstIndex(where: { $0.holds(t) }), let m = maskLayer(n, size) {
            img = source.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: m]).cropped(to: source.extent)
        }
        let dirty = OverlayRenderer.dirtyRect(strokes: strokes, clicks: clicks, at: t, size: size)
        if !dirty.isNull, let o = OverlayRenderer.image(rect: dirty, size: size, { ctx in
            OverlayRenderer.draw(strokes: strokes, clicks: clicks, at: t, in: ctx, size: size)
        }) { img = o.composited(over: img) }

        if let v = zoom?.viewport(at: t), v.width < 0.999 {
            let crop = CGRect(x: v.minX * size.width, y: (1 - v.maxY) * size.height, width: v.width * size.width, height: v.height * size.height)
            img = img.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .transformed(by: CGAffineTransform(scaleX: 1 / v.width, y: 1 / v.height))
        }
        if let c = captions.first(where: { t >= $0.span.start && t < $0.span.end }), let i = caption(c.text, size) {
            img = i.composited(over: img)
        }
        if let k = keys.first(where: { t >= $0.span.start && t < $0.span.end }), let i = keyLayer(k.text, size) { img = i.composited(over: img) }
        if let m = markLayer(size) { img = m.composited(over: img) }
        if let i = stampLayer(t, size) { img = i.composited(over: img) }
        return img.cropped(to: source.extent)
    }

    /// Nothing to add at this moment, so the recorded frame can be used as it is.
    func plain(at outputTime: Double) -> Bool {
        guard mark == nil, stamp == nil else { return false }
        let t = map.source(at: outputTime)
        return masks.at(t).isEmpty && !strokes.contains { $0.opacity(at: t) > 0 } && !clicks.contains { t >= $0.time && t < $0.time + Click.duration }
            && !captions.contains { t >= $0.span.start && t < $0.span.end } && !keys.contains { t >= $0.span.start && t < $0.span.end } && (zoom?.viewport(at: t).width ?? 1) >= 0.999
    }

    /// Equal for two moments that look the same over the same source frame; nil while something moves.
    func look(at outputTime: Double) -> [Double]? {
        let t = map.source(at: outputTime)
        if strokes.contains(where: { $0.opacity(at: t) > 0 }) || clicks.contains(where: { t >= $0.time && t < $0.time + Click.duration }) { return nil }
        var k: [Double] = []
        for i in masks.at(t) { k.append(Double(i)) }
        k.append(-1); if !camera.isEmpty { k.append(Double(camera.firstIndex { $0.holds(t) } ?? -1)) }
        k.append(Double(captions.firstIndex { t >= $0.span.start && t < $0.span.end } ?? -1))
        k.append(Double(keys.firstIndex { t >= $0.span.start && t < $0.span.end } ?? -1))
        if let s = stamp { k.append(s.later(by: t).date.timeIntervalSince1970.rounded(.down)) }
        if let v = zoom?.viewport(at: t) { k += [v.minX, v.minY, v.width, v.height] }
        return k
    }

    /// The areas stay the same for many frames in a row, so their shapes are drawn once.
    private func covers(_ n: [Int], _ size: CGSize) -> [Privacy.Cover] {
        lock.lock(); defer { lock.unlock() }
        if let h = hiding, h.0 == n, h.1 == size { return h.2 }
        let c = Privacy.covers(n.map { masks.all[$0].rect }, size); hiding = (n, size, c); return c
    }
    private func maskLayer(_ n: Int, _ size: CGSize) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        if let c = cameraMask, c.0 == n, c.1 == size { return c.2 }
        let i = camera[n].mask(size); cameraMask = (n, size, i); return i
    }
    private func markLayer(_ size: CGSize) -> CIImage? {
        guard let mark else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let m = markImage, m.0 == size { return m.1 }
        let i = mark.overlay(size: size, beside: stamp); markImage = (size, i); return i
    }
    private func stampLayer(_ t: Double, _ size: CGSize) -> CIImage? {
        guard let s = stamp?.later(by: t) else { return nil }
        let text = s.text
        lock.lock(); defer { lock.unlock() }
        if let c = stampImage, c.0 == text, c.1 == size { return c.2 }
        let i = s.overlay(size: size); stampImage = (text, size, i); return i
    }
    private func keyLayer(_ s: String, _ size: CGSize) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        if let c = keyImage, c.0 == s, c.1 == size { return c.2 }
        let i = KeyPress.image(s, size: size, raised: !captions.isEmpty); keyImage = (s, size, i); return i
    }
    private func caption(_ s: String, _ size: CGSize) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        if let c = cached, c.0 == s, c.1 == size { return c.2 }
        let i = OverlayRenderer.captionImage(s, size: size)
        cached = (s, size, i)
        return i
    }
}
