import CoreImage
import Vision

/// Finds private things in a stream of frames. Remembers the last frame, so only the rows
/// that changed are read again. Use one per stream, from one thread at a time.
public final class Scanner {
    /// What the last read said, line by line.
    public private(set) var lines: [String] = []
    private let lock = NSLock()
    private var last: Gray?, words: [Privacy.Hit] = [], context: CIContext?
    public init() {}

    /// Brightness at full size, tightly packed.
    struct Gray {
        var w: Int, h: Int, px: [UInt8]
        init(_ b: CVPixelBuffer) {
            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            w = CVPixelBufferGetWidthOfPlane(b, 0); h = CVPixelBufferGetHeightOfPlane(b, 0)
            let from = CVPixelBufferGetBaseAddressOfPlane(b, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(b, 0), (w, h) = (w, h)
            px = [UInt8](unsafeUninitializedCapacity: w * h) { to, n in
                for y in 0..<h { memcpy(to.baseAddress! + y * w, from + y * stride, w) }
                n = w * h
            }
        }
        init(_ i: CGImage) {
            w = i.width; h = i.height
            var p = [UInt8](repeating: 255, count: w * h)
            if let c = CGContext(data: &p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                c.interpolationQuality = .none; c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            px = p
        }
    }

    /// Rows where the brightness changed; a few noisy pixels don't count.
    private static func changed(_ a: Gray, _ b: UnsafePointer<UInt8>, _ stride: Int, stopAtFirst: Bool = false) -> [Range<Int>] {
        var out: [Range<Int>] = []
        a.px.withUnsafeBufferPointer { p in
            for y in Swift.stride(from: 0, to: a.h, by: 2) {
                let r = p.baseAddress! + y * a.w, q = b + y * stride
                if memcmp(r, q, a.w) == 0 { continue }
                var n = 0, x = 0
                while x < a.w { if abs(Int(r[x]) - Int(q[x])) > 24 { n += 1; if n > 1 { break } }; x += 2 }
                guard n > 1 else { continue }
                if let l = out.last, y - l.upperBound < 48 { out[out.count - 1] = l.lowerBound..<(y + 2) } else { out.append(y..<(y + 2)) }
                if stopAtFirst { return }
            }
        }
        return out
    }
    /// True when `b` shows something the last scanned frame didn't.
    func differs(_ b: CVPixelBuffer) -> Bool {
        guard let l = last, l.w == CVPixelBufferGetWidthOfPlane(b, 0), l.h == CVPixelBufferGetHeightOfPlane(b, 0) else { return true }
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        return !Self.changed(l, CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRowOfPlane(b, 0), stopAtFirst: true).isEmpty
    }

    public func scan(_ cg: CGImage) throws -> [Privacy.Hit] {
        try scan(Gray(cg), media: { Privacy.media(cg) }) { VNImageRequestHandler(cgImage: cg) }
    }
    public func scan(_ b: CVPixelBuffer) throws -> [Privacy.Hit] {
        try scan(Gray(b), media: { self.media(b) }) { VNImageRequestHandler(cvPixelBuffer: b) }
    }

    private func media(_ b: CVPixelBuffer) -> [CGRect] {
        let i = CIImage(cvPixelBuffer: b), (w, h) = Privacy.mediaSize(Int(i.extent.width), Int(i.extent.height))
        if context == nil { context = CIContext(options: [.cacheIntermediates: false]) }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        context!.render(i.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / i.extent.width, y: CGFloat(h) / i.extent.height)), toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return Privacy.media(px, w, h)
    }

    private func scan(_ g: Gray, media: @escaping () -> [CGRect], handler: @escaping () -> VNImageRequestHandler) throws -> [Privacy.Hit] {
        Recognizer.prepare()
        var rows = [0..<g.h]
        if let l = last, l.w == g.w, l.h == g.h { rows = g.px.withUnsafeBufferPointer { Self.changed(l, $0.baseAddress!, g.w) } }
        // One read of a tall area beats several side by side, so only far-apart changes are split.
        let margin = 110
        while rows.count > 1, rows.count > 2 || rows.reduce(0, { $0 + $1.count + 2 * margin }) * 10 > g.h * 6 {
            let i = (1..<rows.count).min { rows[$0].lowerBound - rows[$0 - 1].upperBound < rows[$1].lowerBound - rows[$1 - 1].upperBound }!
            rows[i - 1] = rows[i - 1].lowerBound..<rows[i].upperBound; rows.remove(at: i)
        }
        let areas = rows
        lines = []
        var found = [Result<[Privacy.Hit], Error>](repeating: .success([]), count: areas.count + 2)
        found.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: areas.count + 2) { i in
                autoreleasepool {
                    if i == areas.count { out[i] = .success(media().map { Privacy.Hit(rect: $0, key: "media") }); return }
                    if i == areas.count + 1 { out[i] = Result { try Recognizer.retry { try Self.faces(handler()) } }; return }
                    let r = max(0, areas[i].lowerBound - margin)..<min(g.h, areas[i].upperBound + margin)
                    out[i] = Result { try Recognizer.retry { try self.text(handler(), rows: r, keep: areas[i], g) } }
                }
            }
        }
        let fresh = try found.prefix(rows.count).flatMap { try $0.get() }, whole = try found.suffix(2).flatMap { try $0.get() }
        // Rows that didn't change keep what was found in them before.
        let H = CGFloat(g.h)
        words = words.filter { h in !rows.contains { h.rect.minY * H < CGFloat($0.upperBound) && h.rect.maxY * H > CGFloat($0.lowerBound) } } + fresh
        last = g
        return words + whole
    }

    private static func faces(_ h: VNImageRequestHandler) throws -> [Privacy.Hit] {
        let r = VNDetectFaceRectanglesRequest()
        try h.perform([r.ready])
        return (r.results ?? []).map { f in
            let b = f.boundingBox
            return Privacy.Hit(rect: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height).insetBy(dx: -b.width * 0.25, dy: -b.height * 0.3).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), key: "face")
        }
    }

    private func text(_ handler: VNImageRequestHandler, rows: Range<Int>, keep: Range<Int>, _ g: Gray) throws -> [Privacy.Hit] {
        let t = VNRecognizeTextRequest()
        t.recognitionLevel = .accurate
        t.usesLanguageCorrection = false
        let W = CGFloat(g.w), H = CGFloat(g.h), roi = CGRect(x: 0, y: 1 - CGFloat(rows.upperBound) / H, width: 1, height: CGFloat(rows.count) / H)
        t.regionOfInterest = roi
        try handler.perform([t.ready])
        let lines = t.results ?? []
        lock.withLock { self.lines += lines.compactMap { $0.topCandidates(1).first?.string } }
        var out = [[Privacy.Hit]](repeating: [], count: lines.count)
        out.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out, lines = lines
            DispatchQueue.concurrentPerform(iterations: lines.count) { n in
                let o = lines[n]
                guard let c = o.topCandidates(1).first else { return }
                for r in Privacy.find(in: c.string) {
                    // Boxes come back relative to the strip, bottom-left origin.
                    let b = (try? c.boundingBox(for: r))?.boundingBox ?? o.boundingBox
                    let px = CGRect(x: b.minX * W, y: CGFloat(rows.lowerBound) + (1 - b.maxY) * CGFloat(rows.count), width: b.width * W, height: b.height * CGFloat(rows.count))
                    guard px.maxY > CGFloat(keep.lowerBound), px.minY < CGFloat(keep.upperBound) else { continue }
                    let f = Self.fit(px, g, first: r.lowerBound == c.string.startIndex, last: r.upperBound == c.string.endIndex)
                    out[n].append(Privacy.Hit(rect: CGRect(x: f.minX / W, y: f.minY / H, width: f.width / W, height: f.height / H).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), key: String(c.string[r])))
                }
            }
        }
        return out.flatMap { $0 }
    }

    /// The recogniser only knows roughly where a word starts inside its line, so move each
    /// side to the nearest real gap between words.
    static func fit(_ r: CGRect, _ g: Gray, first: Bool, last: Bool) -> CGRect {
        let h = r.height, y0 = max(0, Int(r.minY + h * 0.1)), y1 = min(g.h - 1, Int(r.maxY - h * 0.1)), need = max(3, Int(h * 0.17))
        guard y1 > y0 else { return r }
        func blank(_ x: Int) -> Bool {
            guard x >= 0, x < g.w else { return true }
            var lo: UInt8 = 255, hi: UInt8 = 0, y = y0
            while y <= y1 { let v = g.px[y * g.w + x]; lo = min(lo, v); hi = max(hi, v); y += 1 }
            return hi - lo < 26
        }
        /// Edge of the ink next to the gap nearest to `x`; `side` is +1 when the text lies to the right.
        func snap(_ x: CGFloat, side: Int) -> CGFloat? {
            let from = Int(x - h * 0.9), to = Int(x + h * 0.9)
            var best: CGFloat?, cost = CGFloat.infinity, start: Int?
            for i in from...(to + 1) {
                if i <= to, blank(i) { if start == nil { start = i } } else if let s = start {
                    if i - s >= need || s == from || i > to {
                        let e = CGFloat(side > 0 ? i : s), inward = (e - x) * CGFloat(side) > 0
                        let d = abs(e - x) * (inward ? 1.6 : 1)
                        // A gap that runs out of view has no ink edge there.
                        if !(side > 0 ? i > to : s == from), d < cost { best = e; cost = d }
                    }
                    start = nil
                }
            }
            return best
        }
        let pad = max(2, h * 0.06)
        let x0 = snap(r.minX, side: 1).map { $0 - pad } ?? r.minX - h * (first ? 0.25 : 0.12)
        let x1 = snap(r.maxX, side: -1).map { $0 + pad } ?? r.maxX + h * (last ? 0.25 : 0.12)
        guard x1 - x0 > h * 0.3 else { return r.insetBy(dx: -h * 0.15, dy: -h * 0.1) }
        return CGRect(x: x0, y: r.minY - h * 0.08, width: x1 - x0, height: h * 1.16)
    }
}
