import AVFoundation
import CoreImage
import NaturalLanguage
import Vision

/// Finds names, numbers, IDs and media. Runs on models that ship with macOS.
public enum Privacy {
    public struct Hit: Equatable, Sendable {
        /// Normalized, top-left origin.
        public var rect: CGRect
        /// The hidden text, used only to follow it between frames.
        public var key: String
        public init(rect: CGRect, key: String) { self.rect = rect; self.key = key }
    }

    // MARK: Text

    /// Group 1, where there is one, is the private part; the rest is context that stays readable.
    private static let regexes = [
        #"(?:USD|EUR|GBP|COP|MXN|[$€£¥])\s?\d[\d.,]*\d|[$€£¥]\s?\d|\b\d[\d.,]*\s?(?:USD|EUR|GBP|COP|MXN|[€£¥])"#,   // money
        #"(?<![\w.])\+\d[\d()\s.\-]{6,}\d"#,                                              // international phone
        #"(?<![\w.])\(?\d{3}\)?[\s.\-]\d{3}[\s.\-]\d{4}\b"#,                              // local phone
        #"\b\d{3}-\d{2}-\d{4}\b"#,                                                        // social security
        #"(?<![\w.])\d(?:[ \-]?\d){11,18}\b"#,                                            // card, IBAN digits
        #"(?<![\w.,:/])\d{5,}(?![\w.,:/]*\d|\s?(?:px|ms|KB|MB|GB|TB|kB|%))"#,             // long plain numbers
        #"\b[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\b"#,                       // UUID
        #"\b(?=(?:[A-Za-z_\-]*\d){3})(?=[\d_\-]*[A-Za-z])[A-Za-z0-9_\-]{8,}\b"#,             // mixed IDs
        #"\b[a-z]{2,8}_(?=[A-Za-z0-9]*\d)[A-Za-z0-9]{6,}\b"#,                                // cus_N8x2kQ71
        // A short number counts when a label says what it is.
        #"(?i)\b(?:account|acct|card|ending(?: in)?|pin|code|otp|passport|licen[cs]e|ssn|tax id|customer|member|invoice|order|ticket|case|policy|patient|routing|iban|id|cuenta|tarjeta|c[eé]dula|factura|pedido)\b(?: (?:number|no\.?|id|code|ending|in|n[uú]mero))*\s*[:#•*.]*\s*((?=[A-Z\-]*\d)[A-Z0-9][A-Z0-9\-]{2,})\b"#,
        #"(?i)(?:password|passwd|secret|token|api[_-]?key)["']?\s*[:=]\s*["']?([^\s"']{6,})"#,
    ].map { try! NSRegularExpression(pattern: $0) }
    private static let detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    public static func find(in text: String) -> [Range<String.Index>] {
        var found = Sensitive.find(in: text).filter { $0.kind != .secret }.map(\.range)
        let all = NSRange(text.startIndex..., in: text)
        for re in regexes { found += re.matches(in: text, range: all).compactMap { m in
            let g = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range
            return Range(g, in: text)
        } }
        if text.count > 12, text.contains(where: \.isNumber) { found += detector.matches(in: text, range: all).compactMap { Range($0.range, in: text) } }
        found += Names.find(in: text)
        var out: [Range<String.Index>] = []
        for r in found.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let l = out.last, r.lowerBound <= l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, r.upperBound) } else { out.append(r) }
        }
        return out
    }
    /// False while the system can't tell people's names, so that whoever relies on it can say so.
    public static func canFindNames() async -> Bool { await Names.prepare() }
    public static func redact(_ text: String) -> String {
        var s = text
        for r in find(in: text).reversed() { s.replaceSubrange(r, with: "•••") }
        return s
    }

    // MARK: Images

    public static func scan(_ cg: CGImage) throws -> [Hit] { try read(cg).hits }

    /// What is private and what it says. Very tall pictures are read in overlapping parts,
    /// because small text is missed when a whole page is looked at in one go.
    public static func read(_ cg: CGImage) throws -> (hits: [Hit], lines: [String]) {
        var hits: [Hit] = [], lines: [String] = []
        let H = CGFloat(cg.height)
        // One at a time: macOS queues them anyway.
        for r in parts(cg.width, cg.height) {
            guard let i = r.count == cg.height ? cg : cg.cropping(to: CGRect(x: 0, y: r.lowerBound, width: cg.width, height: r.count)) else { throw MovieError("The picture could not be read.") }
            let s = Scanner()
            hits += try s.scan(i).map { Hit(rect: CGRect(x: $0.rect.minX, y: (CGFloat(r.lowerBound) + $0.rect.minY * CGFloat(r.count)) / H, width: $0.rect.width, height: $0.rect.height * CGFloat(r.count) / H), key: $0.key) }
            // The overlap is read twice.
            let before = Set(lines.suffix(40)); lines += s.lines.filter { !before.contains($0) }
        }
        return (hits, lines)
    }
    static func parts(_ w: Int, _ h: Int) -> [Range<Int>] {
        let part = max(w, 1600), over = 260
        guard h > part * 3 / 2 else { return [0..<h] }
        var out: [Range<Int>] = [], y = 0
        while true { let end = min(h, y + part); out.append(max(0, end - part)..<end); if end == h { return out }; y = end - over }
    }

    /// Photos and video have many colours in every small patch and no dominant
    /// background; text and controls are nearly always the opposite.
    static func media(_ cg: CGImage) -> [CGRect] {
        let (w, h) = mediaSize(cg.width, cg.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        c.interpolationQuality = .medium
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return media(px, w, h)
    }
    static func mediaSize(_ w: Int, _ h: Int) -> (Int, Int) {
        let k = min(1, 960 / CGFloat(max(w, h)))
        return (max(8, Int(CGFloat(w) * k)), max(8, Int(CGFloat(h) * k)))
    }
    /// RGBA pixels, top row first.
    static func media(_ px: [UInt8], _ w: Int, _ h: Int) -> [CGRect] {
        let cell = 8
        let cols = w / cell, rows = h / cell
        var on = [Bool](repeating: false, count: cols * rows), soft = on
        /// Antialiased text is a blend of just two far-apart colours, however many shades that makes.
        func isText(_ used: [Int]) -> Bool {
            let c = used.map { SIMD3<Float>(Float($0 >> 12), Float($0 >> 6 & 63), Float($0 & 63)) }
            guard let a = c.min(by: { $0.sum() < $1.sum() }), let b = c.max(by: { $0.sum() < $1.sum() }) else { return false }
            let d = b - a, len = (d * d).sum()
            guard len > 900 else { return false }
            return c.allSatisfy { let v = $0 - a, off = v - d * ((v * d).sum() / len); return (off * off).sum() < 30 }
        }
        var counts = [UInt8](repeating: 0, count: 1 << 18), used: [Int] = []
        for r in 0..<rows { for q in 0..<cols {
            used.removeAll(keepingCapacity: true)
            var top: UInt8 = 0
            for y in 0..<cell { for x in 0..<cell {
                let i = ((r * cell + y) * w + q * cell + x) * 4
                let v = Int(px[i] >> 2) << 12 | Int(px[i + 1] >> 2) << 6 | Int(px[i + 2] >> 2)
                if counts[v] == 0 { used.append(v) }
                counts[v] += 1; top = max(top, counts[v])
            } }
            on[r * cols + q] = used.count >= 14 && top <= 18 && !isText(used)
            soft[r * cols + q] = used.count >= 2 && top < 60
            for v in used { counts[v] = 0 }
        } }
        var out: [CGRect] = []
        for s in on.indices where on[s] {
            var stack = [s], n = 0, x0 = cols, x1 = 0, y0 = rows, y1 = 0
            on[s] = false
            while let i = stack.popLast() {
                let x = i % cols, y = i / cols
                n += 1; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                // Reach over one quiet patch, so a plain sky doesn't split a photo.
                for dy in -2...2 { for dx in -2...2 {
                    let a = x + dx, b = y + dy
                    if a >= 0, a < cols, b >= 0, b < rows, on[b * cols + a] { on[b * cols + a] = false; stack.append(b * cols + a) }
                } }
            }
            // Take in the quieter parts of a photo, such as sky, up to its edge.
            func open(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>) -> Bool {
                var hit = 0
                for y in ys { for x in xs where soft[y * cols + x] { hit += 1 } }
                return Double(hit) >= 0.8 * Double(xs.count * ys.count)
            }
            if x1 - x0 >= 2, y1 - y0 >= 2 {
                while y0 > 0, open(x0...x1, (y0 - 1)...(y0 - 1)) { y0 -= 1; n += x1 - x0 + 1 }
                while y1 < rows - 1, open(x0...x1, (y1 + 1)...(y1 + 1)) { y1 += 1; n += x1 - x0 + 1 }
                while x0 > 0, open((x0 - 1)...(x0 - 1), y0...y1) { x0 -= 1; n += y1 - y0 + 1 }
                while x1 < cols - 1, open((x1 + 1)...(x1 + 1), y0...y1) { x1 += 1; n += y1 - y0 + 1 }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            guard bw >= 3, bh >= 3, Double(n) >= 0.35 * Double(bw * bh) else { continue }
            out.append(CGRect(x: CGFloat(x0 * cell) / CGFloat(w), y: CGFloat(y0 * cell) / CGFloat(h), width: CGFloat(bw * cell) / CGFloat(w), height: CGFloat(bh * cell) / CGFloat(h))
                .insetBy(dx: -CGFloat(cell) / CGFloat(w), dy: -CGFloat(cell) / CGFloat(h)).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
        }
        return out
    }

    // MARK: Hiding

    /// Coarser than a line is tall, so there is nothing left to read back.
    private static func cell(_ r: CGRect, _ size: CGSize) -> CGFloat { max(10, min(min(r.width, r.height) * 0.9, max(size.width, size.height) / 24)) }
    private static func pixels(_ n: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: n.minX * size.width, y: n.minY * size.height, width: n.width * size.width, height: n.height * size.height).integral.intersection(CGRect(origin: .zero, size: size))
    }

    private static func rounded(_ r: CGRect) -> CGPath {
        let k = min(12, min(r.width, r.height) * 0.16)
        return CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
    }

    /// Video frames. Areas of similar size share one pass, so many cost about as much as one.
    public static func hide(_ rects: [CGRect], in image: CIImage) -> CIImage { hide(covers(rects, image.extent.size), in: image) }

    /// Areas of similar size: how coarse, where, and their shapes in white. Stays the same for as long as the areas do.
    struct Cover { let cell: CGFloat, at: CGRect, mask: CIImage?, areas: [CGRect] }
    static func covers(_ rects: [CGRect], _ size: CGSize) -> [Cover] {
        var groups: [Int: [CGRect]] = [:]
        for n in rects { let r = pixels(n, size); if !r.isEmpty { groups[Int(log2(cell(r, size)).rounded(.up)), default: []].append(r) } }
        return groups.sorted { $0.key < $1.key }.map { k, list in
            let all = list.reduce(CGRect.null) { $0.union($1) }, at = CGRect(x: all.minX, y: size.height - all.maxY, width: all.width, height: all.height)
            let ctx = CGContext(data: nil, width: Int(all.width), height: Int(all.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            ctx?.translateBy(x: 0, y: all.height); ctx?.scaleBy(x: 1, y: -1)
            ctx?.setFillColor(gray: 1, alpha: 1); for r in list { ctx?.addPath(rounded(r.offsetBy(dx: -all.minX, dy: -all.minY))) }; ctx?.fillPath()
            let mask = ctx?.makeImage().map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]).transformed(by: CGAffineTransform(translationX: at.minX, y: at.minY)) }
            return Cover(cell: CGFloat(1 << k), at: at, mask: mask, areas: list.map { CGRect(x: $0.minX, y: size.height - $0.maxY, width: $0.width, height: $0.height) })
        }
    }
    static func hide(_ covers: [Cover], in image: CIImage) -> CIImage {
        var out = image
        for v in covers {
            // Without memory for a mask, plain gray: never readable.
            guard let mask = v.mask else { for r in v.areas { out = CIImage(color: .gray).cropped(to: r).composited(over: out) }; continue }
            let c = v.cell, at = v.at
            // As in pictures: shrunk so that every dot is the average of what was there, and stretched back.
            let soft = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 1 / c, y: 1 / c), highQualityDownsample: true)
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.5])
                .samplingLinear().transformed(by: CGAffineTransform(scaleX: c, y: c)).cropped(to: at)
            out = soft.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: mask]).cropped(to: image.extent)
        }
        return out
    }
    private static let context = CIContext()
    public static func hide(_ hits: [Hit], in cg: CGImage) -> CGImage? {
        guard !hits.isEmpty else { return cg }
        let w = cg.width, h = cg.height, size = CGSize(width: w, height: h), space = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        c.draw(cg, in: CGRect(origin: .zero, size: size))
        c.interpolationQuality = .high
        for n in hits.map(\.rect) {
            let r = pixels(n, size)
            guard !r.isEmpty else { continue }
            // Shrunk to a few dots and stretched back.
            let k = cell(r, size), tw = max(1, Int((r.width / k).rounded())), th = max(1, Int((r.height / k).rounded()))
            guard let part = cg.cropping(to: r), let tiny = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
            tiny.interpolationQuality = .medium
            tiny.draw(part, in: CGRect(x: 0, y: 0, width: tw, height: th))
            guard var t = tiny.makeImage() else { return nil }
            if th > 2 {
                // Pictures: a true soft blur of those few dots, so they look like frosted glass and not like tiles.
                let i = CIImage(cgImage: t).samplingLinear().clampedToExtent().transformed(by: CGAffineTransform(scaleX: r.width / CGFloat(tw), y: r.height / CGFloat(th)))
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: k * 0.45])
                guard let soft = context.createCGImage(i, from: CGRect(origin: .zero, size: r.size), format: .RGBA8, colorSpace: space) else { return nil }
                t = soft
            }
            let to = CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
            c.saveGState(); c.addPath(rounded(to)); c.clip(); c.draw(t, in: to); c.restoreGState()
        }
        return c.makeImage()
    }

    // MARK: Video

    public struct Mask: Codable, Equatable, Sendable {
        public var rect: CGRect, start: Double, end: Double
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.0015 && abs(a.minY - b.minY) < 0.0015 && abs(a.maxX - b.maxX) < 0.0015 && abs(a.maxY - b.maxY) < 0.0015
    }

    /// Checks a finished recording. New recordings are checked while they run; this is for
    /// switching privacy on afterwards.
    public static func scan(video url: URL, duration: Double, camera: [CameraSpot] = [], progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [Mask] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MovieError("The recording has no video.") }
        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            out.alwaysCopiesSampleData = false
            reader.add(out)
            guard reader.startReading() else { throw reader.error ?? MovieError("Could not read the recording.") }
            let scanner = Scanner(), path = MaskPath()
            var lastLook = -1.0, pending: (CVPixelBuffer, Double)?
            func look(_ b: CVPixelBuffer, _ t: Double) throws {
                path.look(at: t, hits: CameraSpot.spare(try scanner.scan(b), in: camera.isEmpty ? nil : camera.filter { $0.start <= t && $0.end >= t - CameraSpot.settle }.reduce(CGRect.null) { $0.union($1.rect) }))
                lastLook = t; pending = nil
                progress(min(0.99, t / max(duration, 0.01)))
            }
            while let sb = out.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let b = sb.imageBuffer else { continue }
                let t = sb.presentationTimeStamp.seconds
                try autoreleasepool {
                    // The screen rested on the pending frame, so that frame matters.
                    if let p = pending, t - p.1 > 0.12 { try look(p.0, p.1) }
                    if !scanner.differs(b), pending == nil { return }
                    path.add(b, at: t)
                    if t - lastLook >= 0.25 { try look(b, t) } else { pending = (b, t) }
                }
            }
            if reader.status == .failed { throw reader.error ?? MovieError("Could not read the recording.") }
            if let p = pending { try look(p.0, p.1) }
            return path.finish(duration: duration)
        }.value
    }
}
