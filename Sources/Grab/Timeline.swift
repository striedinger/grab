import AVFoundation
import GrabCore
import SwiftUI

struct TimeLabel: View {
    @ObservedObject var head: Playhead
    let map: TimeMap
    private func clock(_ s: Double) -> String { let s = max(0, s); return String(format: "%d:%04.1f", Int(s) / 60, (s * 10).rounded(.down) / 10 - Double(Int(s) / 60 * 60)) }
    var body: some View {
        let now = map.output(at: head.time) ?? map.kept.prefix { $0.end <= head.time }.reduce(0) { $0 + $1.length }
        VStack(alignment: .trailing, spacing: 1) {
            Text(clock(now)).font(.system(size: 13, weight: .semibold)).contentTransition(.identity)
            Text(clock(map.outputDuration)).font(.system(size: 11)).foregroundStyle(.secondary)
        }.monospacedDigit().frame(width: 52, alignment: .trailing).accessibilityElement(children: .ignore).accessibilityLabel("\(clock(now)) of \(clock(map.outputDuration))")
    }
}

/// The recording as a strip of pictures with trim handles, and what was added to it above.
struct FilmTimeline: View {
    @ObservedObject var m: EditorModel
    @State private var trim: Span?
    static let strip: CGFloat = 54, row: CGFloat = 24, gap: CGFloat = 5, handle: CGFloat = 12

    private struct Item: Identifiable {
        let id: UUID, pick: Pick, start: Double, end: Double, title: String, icon: String, color: Color, row: Int
    }
    /// Zooms on the first row; marks below them, on as few rows as keep them apart.
    private var items: [Item] {
        let z = m.r.zooms ?? []
        var out = z.map { Item(id: $0.id, pick: .zoom($0.id), start: $0.start, end: $0.end, title: String(format: "%.1f×", $0.scale), icon: "plus.magnifyingglass", color: .accentColor, row: 0) }
        guard m.r.showStrokes else { return out }
        var ends: [Double] = []
        for s in m.r.strokes.sorted(by: { $0.start < $1.start }) {
            let n = ends.firstIndex { $0 <= s.start } ?? (ends.count < 3 ? ends.count : 2)
            if n < ends.count { ends[n] = max(ends[n], s.end) } else { ends.append(s.end) }
            let t = DrawTool.all.first { $0.0 == s.kind }
            out.append(Item(id: s.id, pick: .mark(s.id), start: s.start, end: s.end, title: s.text ?? t?.2 ?? "Mark", icon: t?.1 ?? "hand.tap", color: .orange, row: (z.isEmpty ? 0 : 1) + n))
        }
        return out
    }

    var body: some View {
        let items = items, rows = (items.map(\.row).max() ?? -1) + 1, top = CGFloat(rows) * (Self.row + Self.gap)
        GeometryReader { g in
            let w = g.size.width - Self.handle * 2, d = max(m.r.duration, 0.01), x = { (t: Double) in Self.handle + CGFloat(t / d) * w }
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture { m.pick = nil }
                strip(w, d, x).offset(y: top)
                ForEach(items) { i in
                    TimelineBlock(title: i.title, icon: i.icon, color: i.color, start: i.start, end: i.end, limit: d, scale: w / d, shortest: i.pick.isZoom ? FocusZoom.shortest : 0.4, fromLeft: i.pick.isZoom, picked: m.pick == i.pick,
                                  pick: { m.select(i.pick) }, change: { m.place(i.pick, from: $0, to: $1) }, delete: { m.delete(i.pick) })
                        .offset(x: Self.handle, y: CGFloat(i.row) * (Self.row + Self.gap))
                }
                PlayheadLine(head: m.head, height: top + Self.strip, x: x).allowsHitTesting(false)
            }.coordinateSpace(name: "time")
        }
        .frame(height: top + Self.strip).animation(.snappy(duration: 0.22), value: rows)
    }

    private func strip(_ w: CGFloat, _ d: Double, _ x: @escaping (Double) -> CGFloat) -> some View {
        let t = trim ?? m.r.trim, changed = trim != nil || t.start > 0.01 || t.end < m.r.duration - 0.01, edge = changed ? Color.yellow : Color.primary.opacity(0.18)
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                if m.film.isEmpty { Rectangle().fill(.quaternary) }
                ForEach(m.film.indices, id: \.self) { i in Image(decorative: m.film[i], scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: w / CGFloat(m.film.count), height: Self.strip).clipped() }
            }.frame(width: w, height: Self.strip).offset(x: Self.handle).allowsHitTesting(false)
            // What won't be in the video.
            ForEach(m.r.allCuts, id: \.self) { c in Rectangle().fill(.black.opacity(0.62)).frame(width: max(1.5, x(c.end) - x(c.start)), height: Self.strip).offset(x: x(c.start)).allowsHitTesting(false) }
            Rectangle().fill(.black.opacity(0.62)).frame(width: max(0, x(t.start) - Self.handle), height: Self.strip).offset(x: Self.handle).allowsHitTesting(false)
            Rectangle().fill(.black.opacity(0.62)).frame(width: max(0, x(m.r.duration) - x(t.end)), height: Self.strip).offset(x: x(t.end)).allowsHitTesting(false)
            ForEach(Array(m.r.clicks.enumerated()), id: \.offset) { _, c in Circle().fill(.white).frame(width: 5, height: 5).shadow(color: .black.opacity(0.6), radius: 1).offset(x: x(c.time) - 2.5, y: Self.strip - 11).allowsHitTesting(false) }
            Color.clear.contentShape(Rectangle()).frame(width: w + Self.handle * 2, height: Self.strip)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("time")).onChanged { v in m.scrub(Double((v.location.x - Self.handle) / w) * d) }.onEnded { _ in m.scrubbed() })
            RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(edge, lineWidth: 3).frame(width: x(t.end) - x(t.start) + Self.handle * 2, height: Self.strip).offset(x: x(t.start) - Self.handle).allowsHitTesting(false)
            grip("chevron.compact.left", changed, edge, left: true).offset(x: x(t.start) - Self.handle).gesture(trimming(w, d, start: true)).accessibilityLabel("Trim start")
            grip("chevron.compact.right", changed, edge, left: false).offset(x: x(t.end)).gesture(trimming(w, d, start: false)).accessibilityLabel("Trim end")
        }
        .frame(width: w + Self.handle * 2, height: Self.strip, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: 9, style: .continuous))
    }
    private func grip(_ icon: String, _ on: Bool, _ c: Color, left: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: left ? 9 : 0, bottomLeadingRadius: left ? 9 : 0, bottomTrailingRadius: left ? 0 : 9, topTrailingRadius: left ? 0 : 9, style: .continuous).fill(c)
            .overlay { Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(on ? Color.black.opacity(0.75) : .primary.opacity(0.7)) }
            .frame(width: Self.handle, height: Self.strip).contentShape(Rectangle().inset(by: -5)).pointerStyle(.columnResize).help("Drag to shorten the video")
    }
    private func trimming(_ w: CGFloat, _ d: Double, start: Bool) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("time")).onChanged { v in
            var s = trim ?? m.r.trim
            let t = min(max(Double((v.location.x + (start ? 6 : -6) - Self.handle) / w) * d, 0), d)
            if start { s.start = min(t, s.end - 0.2) } else { s.end = max(t, s.start + 0.2) }
            trim = s; m.scrub(start ? s.start : s.end)
        }.onEnded { _ in if let s = trim { m.r.trim = s }; trim = nil; m.scrubbed() }
    }
}


private struct PlayheadLine: View {
    @ObservedObject var head: Playhead
    let height: CGFloat, x: (Double) -> CGFloat
    var body: some View {
        Capsule().fill(.white).frame(width: 3, height: height + 6).overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.5)).shadow(color: .black.opacity(0.35), radius: 2)
            .offset(x: x(head.time) - 1.5, y: -3)
    }
}

/// Drag it to move it, drag an end to change how long it lasts.
private struct TimelineBlock: View {
    let title: String, icon: String, color: Color, start: Double, end: Double, limit: Double, scale: CGFloat, shortest: Double, fromLeft: Bool, picked: Bool
    let pick: () -> Void, change: (Double, Double) -> Void, delete: () -> Void
    @State private var now: (Double, Double)?
    @State private var over = false
    private enum Part { case left, all, right }
    var body: some View {
        let s = now?.0 ?? start, e = now?.1 ?? end, w = max(16, CGFloat(e - s) * scale)
        HStack(spacing: 5) {
            if w > 26 { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
            if w > 70 { Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1) }
        }
        .foregroundStyle(.white).frame(width: w, height: FilmTimeline.row)
        .background(color.gradient.opacity(picked || over ? 1 : 0.82), in: .rect(cornerRadius: 7, style: .continuous))
        .overlay { if picked { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white, lineWidth: 2) } }
        .shadow(color: .black.opacity(picked ? 0.3 : 0), radius: 3, y: 1)
        .contentShape(Rectangle()).onHover { over = $0 }
        .gesture(drag(.all)).simultaneousGesture(TapGesture().onEnded { pick() })
        .overlay(alignment: .leading) { if fromLeft, w > 30 { end(.left) } }
        .overlay(alignment: .trailing) { if w > 22 { end(.right) } }
        .offset(x: CGFloat(s) * scale)
        .contextMenu { Button("Delete", role: .destructive, action: delete) }
        .help("Drag to move, drag an end to change how long it lasts").accessibilityElement().accessibilityLabel(title).accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton).accessibilityAction { pick() }
    }
    private func end(_ p: Part) -> some View {
        Capsule().fill(.white.opacity(picked || over ? 0.9 : 0)).frame(width: 3, height: 12).frame(width: 10, height: FilmTimeline.row).contentShape(Rectangle()).pointerStyle(.columnResize).gesture(drag(p))
    }
    private func drag(_ p: Part) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("time")).onChanged { v in
            let by = Double(v.translation.width / scale)
            switch p {
            case .left: now = (min(max(0, start + by), end - shortest), end)
            case .right: now = (start, max(min(limit, end + by), start + shortest))
            case .all: let s = min(max(0, start + by), max(0, limit - (end - start))); now = (s, s + end - start)
            }
        }.onEnded { _ in if let n = now { change(n.0, n.1); pick() }; now = nil }
    }
}

/// The frame over the picture that says what a zoom shows. Drag it to move it, a corner to
/// make it smaller or larger; what is outside is dimmed.
final class FocusView: NSView {
    var zoom: FocusZoom? { didSet { if zoom != oldValue, grab == nil { needsDisplay = true; window?.invalidateCursorRects(for: self) }; isHidden = zoom == nil } }
    var onChange: (FocusZoom) -> Void = { _ in }
    private var grab: (corner: Int?, from: CGPoint, frame: CGRect)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func area(_ z: FocusZoom) -> CGRect { let f = z.frame; return CGRect(x: f.minX * bounds.width, y: f.minY * bounds.height, width: f.width * bounds.width, height: f.height * bounds.height) }
    private func corners(_ r: CGRect) -> [CGPoint] { [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)] }
    override func resetCursorRects() {
        guard let z = zoom else { return }
        let r = area(z); addCursorRect(r, cursor: .openHand)
        for (i, c) in corners(r).enumerated() { addCursorRect(CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22), cursor: .frameResize(position: [.topLeft, .topRight, .bottomRight, .bottomLeft][i], directions: .all)) }
    }
    override func draw(_ dirty: NSRect) {
        guard let z = zoom, let c = NSGraphicsContext.current?.cgContext else { return }
        let r = area(z), shape = CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil)
        c.addRect(bounds); c.addPath(shape); c.setFillColor(CGColor(gray: 0, alpha: 0.5)); c.fillPath(using: .evenOdd)
        c.addPath(CGPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 9, cornerHeight: 9, transform: nil)); c.setStrokeColor(.white); c.setLineWidth(3); c.strokePath()
        for p in corners(r) {
            let k = CGRect(x: min(max(p.x, 7), bounds.width - 7) - 6, y: min(max(p.y, 7), bounds.height - 7) - 6, width: 12, height: 12)
            c.setShadow(offset: .zero, blur: 3, color: CGColor(gray: 0, alpha: 0.5)); c.setFillColor(.white); c.fillEllipse(in: k)
            c.setShadow(offset: .zero, blur: 0); c.setFillColor(NSColor.controlAccentColor.cgColor); c.fillEllipse(in: k.insetBy(dx: 2.5, dy: 2.5))
        }
    }
    override func mouseDown(with e: NSEvent) {
        guard let z = zoom else { return }
        let p = convert(e.locationInWindow, from: nil), r = area(z)
        if let i = corners(r).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) < 16 }) { grab = (i, p, z.frame) } else {
            // A click elsewhere brings the frame there.
            if !r.contains(p) { var n = z; n.point = Geometry.normalize(p, in: bounds); n.clicks = nil; zoom = n; needsDisplay = true }
            grab = (nil, p, zoom!.frame); NSCursor.closedHand.set()
        }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let g = grab, var z = zoom else { return }
        let p = convert(e.locationInWindow, from: nil), dx = (p.x - g.from.x) / bounds.width, dy = (p.y - g.from.y) / bounds.height
        if let i = g.corner {
            // The opposite corner stays where it is, and the shape stays that of the picture.
            let left = i == 0 || i == 3, up = i < 2, grow = ((left ? -dx : dx) + (up ? -dy : dy)) / 2
            let room = min(left ? g.frame.maxX : 1 - g.frame.minX, up ? g.frame.maxY : 1 - g.frame.minY)
            let s = min(max(g.frame.width + grow, 1 / FocusZoom.scales.upperBound), min(room, 1 / FocusZoom.scales.lowerBound))
            z.frame = CGRect(x: left ? g.frame.maxX - s : g.frame.minX, y: up ? g.frame.maxY - s : g.frame.minY, width: s, height: s)
        } else {
            let s = g.frame.width; z.frame = CGRect(x: min(max(g.frame.minX + dx, 0), 1 - s), y: min(max(g.frame.minY + dy, 0), 1 - s), width: s, height: s)
        }
        zoom = z; needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) { guard grab != nil else { return }; grab = nil; window?.invalidateCursorRects(for: self); if let z = zoom { onChange(z) } }
}
