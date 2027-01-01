import CoreVideo
import Foundation

/// Every row and every fourth column of a frame's brightness: enough to recognise a word again
/// after it moved, and small enough to keep a second's worth.
struct Sketch {
    let w: Int, h: Int, px: [UInt8]
    init(_ b: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidthOfPlane(b, 0) / 4, h = CVPixelBufferGetHeightOfPlane(b, 0), stride = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        let from = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        self.w = w; self.h = h
        px = [UInt8](unsafeUninitializedCapacity: w * h) { to, n in
            for y in 0..<h { let r = from + y * stride, o = to.baseAddress! + y * w; for x in 0..<w { o[x] = r[x * 4] } }
            n = w * h
        }
    }

    /// Where each item from this frame is in a later or earlier one: its vertical shift in
    /// rows, or nil when it isn't there. Scrolling moves many items alike, so the last
    /// answer is tried first.
    func follow(_ rects: [CGRect], to other: Sketch) -> [Int?] {
        guard w == other.w, h == other.h else { return rects.map { _ in nil } }
        var hint = 0
        return px.withUnsafeBufferPointer { a in other.px.withUnsafeBufferPointer { b in
            rects.map { r in
                let x0 = max(0, Int(r.minX * CGFloat(w))), x1 = min(w - 1, Int(r.maxX * CGFloat(w))), y0 = max(0, Int(r.minY * CGFloat(h))), y1 = min(h - 1, Int(r.maxY * CGFloat(h)))
                guard x1 - x0 > 2, y1 - y0 > 4 else { return nil }
                let sx = max(1, (x1 - x0) / 36), sy = max(1, (y1 - y0) / 12)
                var lo: UInt8 = 255, hi: UInt8 = 0, at: [(Int, Int)] = []
                for y in stride(from: y0, through: y1, by: sy) { for x in stride(from: x0, through: x1, by: sx) { let i = y * w + x; at.append((i, y)); lo = min(lo, a[i]); hi = max(hi, a[i]) } }
                guard hi - lo > 24 else { return nil }   // nothing to hold on to
                func fits(_ d: Int) -> Bool {
                    var sum = 0, n = 0
                    for (i, y) in at where y + d >= 0 && y + d < h {
                        sum += abs(Int(a[i]) - Int(b[i + d * w])); n += 1
                        if n & 15 == 0, sum > at.count * 7 { return false }
                    }
                    // Half a line at the edge of the screen can still be read.
                    return n * 4 >= at.count && sum <= n * 7
                }
                if fits(hint) { return hint }
                if fits(0) { return 0 }
                for d in 1...max(1, h / 2) { if fits(hint + d) { hint += d; return hint }; if fits(hint - d) { hint -= d; return hint } }
                return nil
            }
        } }
    }
}

/// Turns occasional full reads into cover for every frame. Between two reads each item is
/// followed forwards from the first and backwards from the second, so text is covered while
/// it moves and from the moment it scrolls into view.
final class MaskPath {
    private var frames: [(t: Double, s: Sketch)] = [], base: (t: Double, s: Sketch, hits: [Privacy.Hit])?
    private var done: [Privacy.Mask] = [], open: [Privacy.Mask] = []
    var waiting: Int { frames.count }

    func add(_ b: CVPixelBuffer, at t: Double) { add(Sketch(b), at: t) }
    func add(_ s: Sketch, at t: Double) { if frames.last.map({ $0.t < t }) ?? true { frames.append((t, s)) } }

    /// `t` must be the time of a frame that was added. Returns what is hidden on that frame.
    @discardableResult func look(at t: Double, hits found: [Privacy.Hit]) -> [Privacy.Hit] {
        guard let n = frames.firstIndex(where: { $0.t == t }) else { return found }
        let now = frames[n].s
        var hits = found
        if let b = base {
            // Still there pixel for pixel but not recognised this time: it stays hidden.
            for (h, d) in zip(b.hits, b.s.follow(b.hits.map(\.rect), to: now)) where h.key != "media" && h.key != "face" {
                guard let d else { continue }
                let r = h.rect.offsetBy(dx: 0, dy: CGFloat(d) / CGFloat(now.h))
                if !hits.contains(where: { $0.rect.insetBy(dx: -0.002, dy: -0.002).contains(CGPoint(x: r.midX, y: r.midY)) }) { hits.append(.init(rect: r, key: h.key)) }
            }
            cover(b.hits.map(\.rect), b.t, frames[0].t)
        }
        for i in 0..<n {
            let f = frames[i], end = frames[i + 1].t
            var r = place(hits, now, f.s)
            if let b = base { r += place(b.hits, b.s, f.s) }
            cover(r, f.t, end)
        }
        base = (t, now, hits)
        frames.removeFirst(n + 1)
        return hits
    }
    private func place(_ hits: [Privacy.Hit], _ from: Sketch, _ to: Sketch) -> [CGRect] {
        // Not found means it was changing, for example fading in: cover the place it is known from.
        zip(hits, from.follow(hits.map(\.rect), to: to)).map { h, d in h.rect.offsetBy(dx: 0, dy: CGFloat(d ?? 0) / CGFloat(to.h)) }
    }

    private func cover(_ rects: [CGRect], _ a: Double, _ b: Double) {
        let pad = 1.0 / 60, from = max(0, a - pad), to = b + pad
        var next: [Privacy.Mask] = []
        for r in rects where !next.contains(where: { $0.rect.contains(r) }) {
            if let i = open.firstIndex(where: { Privacy.near($0.rect, r) }) { var m = open.remove(at: i); m.end = max(m.end, to); next.append(m) } else { next.append(.init(rect: r, start: from, end: to)) }
        }
        done += open; open = next
    }

    func finish(duration: Double) -> [Privacy.Mask] {
        if let b = base { cover(b.hits.map(\.rect), b.t, duration + 1) }
        done += open; open = []
        return done.sorted { $0.start < $1.start }
    }
}

/// Privacy while recording: checks frames as they arrive, so nothing is left to do at the
/// end, and reports where things are on the newest frame for the preview.
public final class LiveCheck: @unchecked Sendable {
    /// Called for the newest frame, off the main thread.
    public var onPreview: ([CGRect], CVPixelBuffer) -> Void = { _, _ in }
    private let lock = NSLock(), reads = DispatchQueue(label: "privacy.read", qos: .userInitiated), shows = DispatchQueue(label: "privacy.preview", qos: .userInitiated)
    // Guarded by the lock, which is only ever held for a moment: the recording must not wait.
    private var arrived: [(Sketch, Double)] = [], newest: (CVPixelBuffer, Double, CGRect?)?, reading = false, showing = false, complete = true, origin: Double?
    private var known: (Sketch, [Privacy.Hit])?, done: [CheckedContinuation<Void, Never>] = []
    private var camera: [(CGRect, Double)] = []
    public private(set) var readCount = 0
    // Only used by the reading queue, and by finish() once that is idle.
    private let scanner = Scanner(), path = MaskPath()
    public init() {}

    /// Tells where the camera picture is from now on, in host time.
    public func camera(at r: CGRect, since: Double) { lock.withLock { camera.append((r, since)) } }
    /// `time` is host time; the first frame is zero.
    public func add(_ b: CVPixelBuffer, at time: Double) {
        let s = Sketch(b)
        lock.lock(); defer { lock.unlock() }
        if origin == nil { origin = time }
        let t = time - origin!
        guard complete else { return }
        arrived.append((s, t))
        // Only when macOS is still preparing its models; the file is checked afterwards instead.
        if arrived.count > 150 { complete = false; newest = nil; arrived = []; return }
        while camera.count > 1, camera[1].1 < time - CameraSpot.settle { camera.removeFirst() }
        newest = (b, t, camera.isEmpty ? nil : camera.reduce(CGRect.null) { $0.union($1.0) })   // the video can lag behind
        read()
        if !showing, let (from, hits) = known {
            showing = true
            shows.async { [self] in
                let r = zip(hits, from.follow(hits.map(\.rect), to: s)).compactMap { h, d in d.map { h.rect.offsetBy(dx: 0, dy: CGFloat($0) / CGFloat(s.h)) } ?? (h.key == "media" || h.key == "face" ? h.rect : nil) }
                onPreview(r, b)
                lock.withLock { showing = false }
            }
        }
    }
    /// Call with the lock held.
    private func read() {
        guard !reading, let (b, t, own) = newest else { return }
        newest = nil; reading = true
        let frames = arrived; arrived = []
        reads.async { [self] in
            for f in frames { path.add(f.0, at: f.1) }
            let now = frames.last?.0 ?? Sketch(b), found = autoreleasepool { try? scanner.scan(b) }, hits = found.map { path.look(at: t, hits: CameraSpot.spare($0, in: own)) }
            let quiet = lock.withLock {
                if let hits { known = (now, hits); readCount += 1 } else { complete = false; newest = nil; arrived = [] }
                return newest == nil
            }
            if quiet, let hits { shows.async { self.onPreview(hits.map(\.rect), b) } }
            lock.withLock {
                reading = false
                read()
                if !reading { done.forEach { $0.resume() }; done = [] }
            }
        }
    }

    /// Nil when the check couldn't keep up, in which case the file has to be checked.
    public func finish(duration: Double) async -> [Privacy.Mask]? {
        await withCheckedContinuation { c in
            let idle = lock.withLock { if reading { done.append(c) }; return !reading }
            if idle { c.resume() }
        }
        return lock.withLock { complete } ? path.finish(duration: duration) : nil
    }
}
