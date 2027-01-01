import Foundation
import CoreGraphics
import NaturalLanguage
import Translation

/// Puts a picture's text into another language where it stands. Runs on this Mac.
public enum Translator {
    public static func languages() async -> [Locale.Language] {
        let mine = Locale.preferredLanguages.map { Locale.Language(identifier: $0).languageCode }
        func place(_ l: Locale.Language) -> Int { mine.firstIndex(of: l.languageCode) ?? .max }
        return await LanguageAvailability().supportedLanguages.sorted { place($0) != place($1) ? place($0) < place($1) : name($0) < name($1) }
    }
    public static func name(_ l: Locale.Language) -> String { Locale.current.localizedString(forIdentifier: l.minimalIdentifier) ?? l.minimalIdentifier }
    /// What most of it is written in.
    public static func language(of texts: [String]) -> Locale.Language? {
        NLLanguageRecognizer.dominantLanguage(for: texts.joined(separator: "\n")).map { Locale.Language(identifier: $0.rawValue) }
    }
    /// In the same order; what can't be translated stays as it is.
    public static func translate(_ texts: [String], with s: TranslationSession) async throws -> [String] {
        var out = texts
        let ask = texts.enumerated().filter { $0.1.contains(where: \.isLetter) }.map { TranslationSession.Request(sourceText: $0.1, clientIdentifier: "\($0.0)") }
        guard !ask.isEmpty else { return out }
        for r in try await s.translations(from: ask) { if let i = r.clientIdentifier.flatMap(Int.init), out.indices.contains(i) { out[i] = r.targetText } }
        return out
    }

    /// Lines that belong together, as a sentence is only understood whole.
    public struct Block: Equatable, Sendable { public var text: String; public var lines: [CGRect]
        var rect: CGRect { lines.dropFirst().reduce(lines[0]) { $0.union($1) } }
    }
    public static func blocks(_ lines: [TextScanner.Line]) -> [Block] {
        var out: [Block] = []
        for l in lines.sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) where l.text.contains(where: \.isLetter) {
            // It goes on from a line above that is as large, starts at the same edge and ran to the end of its column.
            if let i = out.lastIndex(where: { b in
                let p = b.lines.last!, h = p.height
                return abs(p.minX - l.rect.minX) < h * 0.5 && (0.78...1.28).contains(l.rect.height / h) && (-0.35 * h...0.75 * h).contains(l.rect.minY - p.maxY)
                    && p.width >= max(b.rect.width, l.rect.width) * 0.72 && p.width > h * 12
            }) { out[i].text += " " + l.text; out[i].lines.append(l.rect) } else { out.append(Block(text: l.text, lines: [l.rect])) }
        }
        return out
    }

    /// The picture with each block's text replaced, in the colours it had.
    public static func render(_ image: CGImage, _ blocks: [Block], _ texts: [String]) -> CGImage? {
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let W = image.width, H = image.height
        c.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let data = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = c.bytesPerRow, space = c.colorSpace!
        func px(_ x: Int, _ y: Int) -> SIMD3<Int> { let p = data + y * row + x * 4; return SIMD3(Int(p[2]), Int(p[1]), Int(p[0])) }
        func color(_ v: SIMD3<Int>) -> CGColor { CGColor(colorSpace: space, components: [CGFloat(v.x) / 255, CGFloat(v.y) / 255, CGFloat(v.z) / 255, 1])! }
        func far(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int { let d = a &- b; return abs(d.x) + abs(d.y) + abs(d.z) }

        /// Empty room beside a line, up to twice its width: the other language may need it.
        func room(_ r: CGRect, _ back: SIMD3<Int>) -> (CGFloat, CGFloat) {
            let ys = [r.minY + 2, r.midY, r.maxY - 2].map { min(H - 1, max(0, Int($0))) }, most = Int(r.width) + Int(r.height) * 2
            func free(_ from: Int, _ by: Int) -> CGFloat { var x = from, n = 0; while n < most, x >= 0, x < W, ys.allSatisfy({ far(px(x, $0), back) < 40 }) { x += by; n += 1 }; return CGFloat(n) }
            return (free(Int(r.minX) - 5, -1), free(Int(r.maxX) + 5, 1))
        }
        // Read every colour before anything is painted.
        let looks = blocks.map { b -> (back: SIMD3<Int>, ink: SIMD3<Int>, room: (CGFloat, CGFloat)) in
            let r = b.lines[0].insetBy(dx: -3, dy: -2).intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
            let x0 = max(0, Int(r.minX)), x1 = min(W - 1, Int(r.maxX)), y0 = max(0, Int(r.minY)), y1 = min(H - 1, Int(r.maxY))
            guard x1 > x0, y1 > y0 else { return (SIMD3(255, 255, 255), SIMD3(0, 0, 0), (0, 0)) }
            var edge: [SIMD3<Int>] = []
            for x in stride(from: x0, through: x1, by: max(1, (x1 - x0) / 60)) { edge.append(px(x, y0)); edge.append(px(x, y1)) }
            for y in y0...y1 { edge.append(px(x0, y)); edge.append(px(x1, y)) }
            func middle(_ k: Int) -> Int { edge.map { $0[k] }.sorted()[edge.count / 2] }
            let back = SIMD3(middle(0), middle(1), middle(2))
            // The strokes are what differs most; their edges are blends of both.
            var inside: [(Int, SIMD3<Int>)] = []
            for y in stride(from: y0, through: y1, by: 1) { for x in stride(from: x0, through: x1, by: max(1, (x1 - x0) / 400)) { let v = px(x, y), d = far(v, back); if d > 60 { inside.append((d, v)) } } }
            guard inside.count > 3 else { return (back, back.x + back.y + back.z > 380 ? SIMD3(0, 0, 0) : SIMD3(255, 255, 255), room(b.rect, back)) }
            let top = inside.sorted { $0.0 > $1.0 }.prefix(max(1, inside.count / 6))
            return (back, top.reduce(SIMD3(0, 0, 0)) { $0 &+ $1.1 } / SIMD3(repeating: top.count), room(b.rect, back))
        }
        c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: 1, y: -1)
        #if canImport(AppKit)
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        #else
        UIGraphicsPushContext(c); defer { UIGraphicsPopContext() }
        #endif
        for (n, b) in blocks.enumerated() where texts.indices.contains(n) && texts[n] != b.text {
            let look = looks[n], r = b.rect, own = b.lines.map(\.height).sorted()[b.lines.count / 2]
            // Entries of a menu or list are one size, though they are never read as exactly that.
            let alike = blocks.filter { abs($0.lines[0].minX - r.minX) < own && (0.72...1.39).contains($0.lines[0].height / own) }.map { $0.lines[0].height }.sorted()
            let h = alike.isEmpty ? own : alike[alike.count / 2]
            c.setFillColor(color(look.back)); for l in b.lines { c.fill(l.insetBy(dx: -h * 0.12, dy: -h * 0.08)) }
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byWordWrapping
            let pitch = b.lines.count > 1 ? (b.lines.last!.midY - b.lines[0].midY) / CGFloat(b.lines.count - 1) : 0
            func text(_ size: CGFloat) -> NSAttributedString {
                if pitch > 0 { let p = pitch * size / (h * 0.8); style.minimumLineHeight = p; style.maximumLineHeight = p }
                return NSAttributedString(string: texts[n], attributes: [.font: PlatformFont.systemFont(ofSize: size), .foregroundColor: PlatformColor.from(color(look.ink)), .paragraphStyle: style])
            }
            // Other languages run longer: it gets smaller until it fits where the text was.
            var size = h * 0.8, t = text(size), box = CGSize.zero
            // In the middle of a button it stays in the middle; otherwise it may run on to the right.
            let (left, right) = look.room, centered = b.lines.count == 1 && left < r.width && right < r.width && abs(left - right) < max(h * 0.6, 6)
            let wide = b.lines.count > 1 ? r.width + h * 0.3 : max(r.width + h * 0.3, r.width + (centered ? left + right : right) - h * 0.8), high = r.height + h * 0.35
            while true {
                box = b.lines.count == 1 ? t.size() : t.boundingRect(with: CGSize(width: wide, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil).size
                if box.width <= wide && box.height <= max(high, h * 1.5) || size < h * 0.3 { break }
                size *= 0.95; t = text(size)
            }
            if b.lines.count == 1 { t.draw(at: CGPoint(x: centered ? r.midX - box.width / 2 : r.minX, y: r.midY - box.height / 2)) }
            else { t.draw(with: CGRect(x: r.minX, y: r.midY - box.height / 2, width: wide, height: box.height + 2), options: [.usesLineFragmentOrigin], context: nil) }
        }
        return c.makeImage()
    }
}
