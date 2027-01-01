import CoreGraphics
import Foundation

/// A closer look at one spot for a while. `start` and `end` include moving in and out.
public struct FocusZoom: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var start: Double, end: Double
    /// The middle of what is shown.
    public var point: CGPoint
    public var scale: Double
    /// Made from clicks: the picture follows them until the spot is chosen by hand.
    public var clicks: [Click]?
    public init(start: Double, end: Double, point: CGPoint, scale: Double = 1.8, clicks: [Click]? = nil) { self.start = start; self.end = end; self.point = point; self.scale = scale; self.clicks = clicks }
    public static let shortest = 1.0, scales = 1.2...4.0
    /// The part of the picture it shows.
    public var frame: CGRect {
        get { let s = 1 / scale; func o(_ c: CGFloat) -> CGFloat { min(max(c - s / 2, 0), 1 - s) }; return CGRect(x: o(point.x), y: o(point.y), width: s, height: s) }
        set { scale = min(max(1 / max(newValue.width, 0.01), Self.scales.lowerBound), Self.scales.upperBound); point = CGPoint(x: newValue.midX, y: newValue.midY); clicks = nil }
    }
    public func moved(to t: Double) -> FocusZoom { var z = self; let d = t - start; z.start = t; z.end += d; z.clicks = clicks?.map { Click(point: $0.point, time: $0.time + d) }; return z }
    /// One for each run of clicks.
    public static func following(_ clicks: [Click], duration: Double) -> [FocusZoom] {
        let plan = ZoomPlan(clicks: clicks)
        return plan.shots.map { s in
            FocusZoom(start: max(0, s.start - ZoomPlan.ease), end: min(duration, s.end + ZoomPlan.ease), point: s.focus[0].1, scale: s.scale, clicks: s.focus.map { Click(point: $0.1, time: $0.0) })
        }
    }
}

/// Turns clicks and placed zooms into gentle camera moves: ease in, stay, then ease back out,
/// or straight on to the next one when it is close.
public struct ZoomPlan: Sendable {
    public struct Shot: Equatable, Sendable {
        public var start: Double, end: Double   // fully zoomed between these
        public var focus: [(Double, CGPoint)]
        public var scale: CGFloat
        public static func == (a: Shot, b: Shot) -> Bool { a.start == b.start && a.end == b.end && a.scale == b.scale }
        /// The spot at `t`, gliding from one click to the next.
        func center(_ t: Double) -> CGPoint {
            var p = focus[0].1
            for (time, q) in focus.dropFirst() { p = ZoomPlan.mix(p, q, ZoomPlan.smooth((t - (time - ZoomPlan.ease)) / ZoomPlan.ease)) }
            return p
        }
    }
    public static let ease = 0.55
    public let shots: [Shot]

    public init(clicks: [Click], zooms: [FocusZoom] = [], scale: CGFloat = 1.8, hold: Double = 1.8) {
        var shots: [Shot] = []
        for c in clicks.sorted(by: { $0.time < $1.time }) {
            // Merge when there would be no time to ease out and back in again.
            if let last = shots.last, c.time - last.end < 2 * Self.ease + 0.3 {
                shots[shots.count - 1].end = c.time + hold
                shots[shots.count - 1].focus.append((c.time, c.point))
            } else {
                shots.append(Shot(start: c.time - 0.1, end: c.time + hold, focus: [(c.time, c.point)], scale: scale))
            }
        }
        let placed = zooms.sorted { $0.start < $1.start }.map { z in
            let e = min(Self.ease, (z.end - z.start) / 2)
            return Shot(start: z.start + e, end: z.end - e, focus: (z.clicks?.isEmpty == false ? z.clicks! : [Click(point: z.point, time: z.start)]).map { ($0.time, $0.point) }, scale: z.scale)
        }
        // A placed one wins over clicks, and a later one over an earlier one.
        shots = (shots.filter { s in !placed.contains { $0.start < s.end + Self.ease && $0.end > s.start - Self.ease } } + placed).sorted { $0.start < $1.start }
        for i in shots.indices.dropLast() { shots[i].end = max(shots[i].start, min(shots[i].end, shots[i + 1].start - 0.4)) }
        self.shots = shots
    }

    static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    static func mix(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k) }

    /// Visible part of the frame at `t`, normalized with a top-left origin.
    public func viewport(at t: Double) -> CGRect {
        func view(_ c: CGPoint, _ scale: CGFloat) -> CGRect {
            let side = 1 / scale
            func origin(_ c: CGFloat) -> CGFloat { min(max(c - side / 2, 0), 1 - side) }
            return CGRect(x: origin(c.x), y: origin(c.y), width: side, height: side)
        }
        let full = CGRect(x: 0, y: 0, width: 1, height: 1), i = shots.lastIndex { $0.start <= t }
        if let i, t <= shots[i].end { return view(shots[i].center(t), shots[i].scale) }
        let before = i.map { shots[$0] }, after = shots.first { $0.start > t }
        // No time to go all the way out: move across.
        if let a = before, let b = after, b.start - a.end < 2 * Self.ease + 0.3 {
            let k = Self.smooth((t - a.end) / max(0.01, b.start - a.end))
            return view(Self.mix(a.center(a.end), b.center(b.start), k), a.scale + (b.scale - a.scale) * k)
        }
        if let a = before, t < a.end + Self.ease { return view(a.center(a.end), 1 + (a.scale - 1) * Self.smooth((a.end + Self.ease - t) / Self.ease)) }
        if let b = after, t > b.start - Self.ease { return view(b.center(b.start), 1 + (b.scale - 1) * Self.smooth((t - (b.start - Self.ease)) / Self.ease)) }
        return full
    }
}
