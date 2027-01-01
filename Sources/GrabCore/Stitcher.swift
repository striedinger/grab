import CoreGraphics
import CoreVideo
import Foundation

/// Joins the frames of a page being scrolled into one tall picture. Finds how far each frame
/// moved by matching rows, keeps bars that stay in place only once, and survives scrolling
/// back up. Use from one thread at a time.
public final class Stitcher: @unchecked Sendable {
    public enum Step: Equatable, Sendable { case still, moved, lost, full }
    /// Brightness averages across each row, in 1/32 levels.
    private struct Rows {
        let h: Int, n: Int, v: [Int16]
        init(_ p: UnsafePointer<UInt8>, w: Int, h: Int, stride: Int) {
            let n = min(128, max(1, w / 4))
            self.h = h; self.n = n
            v = [Int16](unsafeUninitializedCapacity: h * n) { out, count in
                nonisolated(unsafe) let out = out, p = p
                DispatchQueue.concurrentPerform(iterations: 8) { part in
                    for y in (h * part / 8)..<(h * (part + 1) / 8) {
                        let row = p + y * stride
                        for b in 0..<n {
                            var s = 0, c = 0, x = b * w / n
                            let end = (b + 1) * w / n
                            while x < end { s += Int(row[x * 4 + 1]) * 2 + Int(row[x * 4 + 2]) + Int(row[x * 4]); c += 1; x += 2 }
                            out[y * n + b] = Int16(s * 8 / max(1, c))
                        }
                    }
                }
                count = h * n
            }
        }
    }
    private struct Piece { let y: Int, rows: Int, data: [UInt8] }

    private let limit: Int
    private var w = 0, h = 0
    private var ref: Rows?, at = 0
    /// The newest frame that was placed; drawn last, as scroll bars have faded by then.
    private var last: CVPixelBuffer?
    /// The frame that reached furthest down, and where it was.
    private var tail: CVPixelBuffer?, tailAt = 0
    private var first: [UInt8] = [], pieces: [Piece] = []
    /// Bars that stay in place, as first seen and as known now.
    private var head = 0, headNow = 0, foot = 0, firstFoot = 0, started = false
    private var top = 0, bottom = 0
    /// Columns that ever moved, in bins.
    private var left = Int.max, right = 0

    public init(maxPixels: Int = 110_000_000) { limit = maxPixels }
    /// Rows so far.
    public var height: Int { started ? head + end - top + foot : h }
    private var end: Int { max(bottom, tailAt + h - foot) }
    public var frameHeight: Int { h }

    /// `b` is BGRA and must keep its contents until the next call.
    public func add(_ b: CVPixelBuffer) -> Step {
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRow(b)
        guard let a = ref else {
            w = CVPixelBufferGetWidth(b); h = CVPixelBufferGetHeight(b)
            ref = Rows(p, w: w, h: h, stride: stride); first = Self.copy(p, stride, 0..<h, w); last = b; tail = b; bottom = h
            return .still
        }
        guard CVPixelBufferGetWidth(b) == w, CVPixelBufferGetHeight(b) == h else { return .lost }
        let n = Rows(p, w: w, h: h, stride: stride)
        guard let m = Self.match(a, n) else { return .lost }
        ref = n; last = b
        guard m.dy != 0 else { return .still }
        if !started { started = true; head = m.head; headNow = m.head; foot = m.foot; firstFoot = m.foot; top = head; bottom = h - foot } else { headNow = min(headNow, m.head); foot = min(foot, m.foot) }
        left = min(left, m.columns.lowerBound); right = max(right, m.columns.upperBound)
        at += m.dy
        if at >= tailAt { tail = b; tailAt = at }
        let from = at + headNow, to = at + h - foot
        if to > bottom { pieces.append(Piece(y: bottom, rows: to - bottom, data: Self.copy(p, stride, (bottom - at)..<(to - at), w))); bottom = to }
        if from < top { pieces.append(Piece(y: from, rows: top - from, data: Self.copy(p, stride, (from - at)..<(top - at), w))); top = from }
        return height * w >= limit ? .full : .moved
    }

    private static func copy(_ p: UnsafePointer<UInt8>, _ stride: Int, _ rows: Range<Int>, _ w: Int) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: rows.count * w * 4) { out, n in
            for (i, y) in rows.enumerated() { memcpy(out.baseAddress! + i * w * 4, p + y * stride, w * 4) }
            n = rows.count * w * 4
        }
    }

    // MARK: Matching

    struct Match { var dy: Int, head: Int, foot: Int, columns: Range<Int> }
    /// How far the page moved from `a` to `b`; nil when they have too little in common.
    private static func match(_ a: Rows, _ b: Rows) -> Match? {
        let n = a.n, h = a.h
        return a.v.withUnsafeBufferPointer { a in b.v.withUnsafeBufferPointer { b in
            let A = a.baseAddress!, B = b.baseAddress!
            func far(_ p: UnsafePointer<Int16>, _ q: UnsafePointer<Int16>) -> Bool {
                var m: Int16 = 0
                for i in 0..<n { m = max(m, abs(p[i] - q[i])) }
                return m > 64
            }
            let changed = (0..<h).map { far(A + $0 * n, B + $0 * n) }
            let some = changed.reduce(0) { $0 + ($1 ? 1 : 0) }
            // A blinking cursor or a clock is not scrolling.
            guard some > max(3, h / 200), let r0 = changed.firstIndex(of: true), let r1 = changed.lastIndex(of: true) else { return Match(dy: 0, head: 0, foot: 0, columns: 0..<0) }
            let y0 = r0, y1 = r1 + 1, size = y1 - y0
            var c0 = n, c1 = 0
            for y in y0..<y1 where changed[y] { for i in 0..<n where abs(A[y * n + i] - B[y * n + i]) > 64 { c0 = min(c0, i); c1 = max(c1, i + 1) } }
            let cols = c1 - c0
            /// Average difference, in 1/32 levels.
            func diff(_ p: UnsafePointer<Int16>, _ q: UnsafePointer<Int16>) -> Int32 {
                var s: Int32 = 0
                for i in c0..<c1 { s &+= Int32(abs(p[i] - q[i])) }
                return s / Int32(cols)
            }
            // Only rows that differ from the one above say anything about position.
            let telling = (max(1, y0)..<y1).filter { diff(B + $0 * n, B + ($0 - 1) * n) > 24 }
            let same = telling.filter { !changed[$0] }.count, moving = telling.filter { changed[$0] }
            let quiet = Match(dy: 0, head: 0, foot: 0, columns: 0..<0)
            guard size >= 48, moving.count >= 8 else { return some < h / 4 ? quiet : nil }
            let count = min(96, moving.count), probe = (0..<count).map { moving[$0 * moving.count / count] }
            let reach = size - max(24, size / 8), least = max(6, count / 12)
            var score = [Float](repeating: 0, count: 2 * reach + 1)
            score.withUnsafeMutableBufferPointer { out in
                nonisolated(unsafe) let out = out, A = A, B = B
                DispatchQueue.concurrentPerform(iterations: 8) { part in
                    for k in ((2 * reach + 1) * part / 8)..<((2 * reach + 1) * (part + 1) / 8) {
                        let dy = k - reach
                        guard dy != 0 else { continue }
                        var seen = 0, hit = 0
                        for r in probe where r + dy >= y0 && r + dy < y1 {
                            seen += 1
                            if diff(A + (r + dy) * n, B + r * n) <= 40 { hit += 1 }
                        }
                        if seen >= least { out[k] = Float(hit) / Float(seen) }
                    }
                }
            }
            let best = score.max() ?? 0
            // Something moved, but the page itself didn't.
            guard best >= 0.6 else { return same * 2 > telling.count || some < h / 4 ? quiet : nil }
            let close = score.indices.filter { score[$0] >= best - 0.04 }.map { $0 - reach }.sorted { abs($0) < abs($1) }.prefix(16)
            func full(_ dy: Int) -> Double {
                var s = 0, c = 0
                for r in Swift.stride(from: max(y0, y0 - dy), to: min(y1, y1 - dy), by: 2) { s += Int(diff(A + (r + dy) * n, B + r * n)); c += 1 }
                return Double(s) / Double(max(1, c))
            }
            // On a page of repeating rows several distances fit; the shortest is the likeliest.
            let scored = close.map { ($0, full($0)) }, low = scored.map(\.1).min() ?? 0
            guard let dy = scored.first(where: { $0.1 <= low + 2 })?.0 else { return nil }
            // What scrolls is only what can be seen to have moved by that much. Anything else, such
            // as a clock or another window beside the page, stays out of it however it changes.
            // A few rows can match by chance, so only longer stretches count.
            var y2 = h, y3 = 0, votes = [Int](repeating: 0, count: n), r = max(y0, y0 - dy)
            let stop = min(y1, y1 - dy)
            while r < stop {
                let from = r
                while r < stop, diff(A + (r + dy) * n, B + r * n) <= 40 { r += 1 }
                if r - from >= 16 {
                    for r in from..<r where changed[r] || changed[r + dy] {
                        y2 = min(y2, r, r + dy); y3 = max(y3, r + 1, r + dy + 1)
                        if changed[r] { for i in 0..<n where abs(A[r * n + i] - B[r * n + i]) > 64 && abs(A[(r + dy) * n + i] - B[r * n + i]) <= 64 { votes[i] += 1 } }
                    }
                }
                r += 1
            }
            guard y3 > y2, let l = votes.firstIndex(where: { $0 >= 3 }), let e = votes.lastIndex(where: { $0 >= 3 }) else { return nil }
            return Match(dy: dy, head: y2, foot: h - y3, columns: l..<(e + 1))
        } }
    }

    // MARK: Result

    public func image() -> CGImage? {
        guard h > 0, let last, let tail else { return nil }
        let row = w * 4, total = height
        // Handed on as it is: a long page is too large to have twice.
        guard let out = NSMutableData(length: total * row) else { return nil }
        memset(out.mutableBytes, 255, out.length)
        CVPixelBufferLockBaseAddress(last, .readOnly); CVPixelBufferLockBaseAddress(tail, .readOnly); defer { CVPixelBufferUnlockBaseAddress(last, .readOnly); CVPixelBufferUnlockBaseAddress(tail, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(last)!.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRow(last)
        let q = CVPixelBufferGetBaseAddress(tail)!.assumingMemoryBound(to: UInt8.self), qs = CVPixelBufferGetBytesPerRow(tail)
        func fill() {
            let o = out.mutableBytes.assumingMemoryBound(to: UInt8.self)
            guard started else { for y in 0..<h { memcpy(o + y * row, p + y * stride, row) }; return }
            first.withUnsafeBufferPointer { f in
                let f = f.baseAddress!
                memcpy(o, f, head * row)
                let from = head, to = h - firstFoot   // the part of the first frame that scrolls
                func line(_ y: Int) -> UnsafeMutablePointer<UInt8> { o + (head + y - top) * row }
                memcpy(line(from), f + from * row, (to - from) * row)
                for s in pieces { s.data.withUnsafeBufferPointer { _ = memcpy(line(s.y), $0.baseAddress!, s.rows * row) } }
                for y in bottom..<end { memcpy(line(y), q + (y - tailAt) * qs, row) }
                for y in max(top, at + headNow)..<min(bottom, at + h - foot) { memcpy(line(y), p + (y - at) * stride, row) }
                for y in 0..<foot { memcpy(o + (total - foot + y) * row, q + (h - foot + y) * qs, row) }
                // A sidebar that never moved is shown once and its background carried on down.
                let bins = ref!.n
                // Blank columns next to the page may belong to it, and need no help either way.
                func blank(_ x: Int) -> Bool {
                    let v = f.advanced(by: from * row + x * 4)
                    return !(from..<to).contains { y in let q = f.advanced(by: y * row + x * 4); return q[0] != v[0] || q[1] != v[1] || q[2] != v[2] }
                }
                var l = left * w / bins, e = right * w / bins
                while l > 0, blank(l - 1) { l -= 1 }
                while e < w, blank(e) { e += 1 }
                let side = [0..<l, e..<w]
                for c in side where !c.isEmpty {
                    func busy(_ y: Int) -> Int { var s = 0, x = c.lowerBound; while x + 2 < c.upperBound { s += abs(Int(f[y * row + x * 4 + 1]) - Int(f[y * row + x * 4 + 9])); x += 2 }; return s }
                    var plain = to - 1, low = Int.max
                    for y in Swift.stride(from: to - 1, to: max(from, to - 400), by: -1) { let b = busy(y); if b < low { low = b; plain = y } }
                    for y in from..<(total - foot) { memcpy(o + y * row + c.lowerBound * 4, f + (y < to ? y : plain) * row + c.lowerBound * 4, c.count * 4) }
                }
            }
        }
        fill()
        guard let d = CGDataProvider(data: out) else { return nil }
        return CGImage(width: w, height: total, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
