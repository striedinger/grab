import GrabCore
import SwiftUI

/// The video as a strip of pictures with trim handles, and what was added to it above.
struct TouchTimeline: View {
    @ObservedObject var m: EditorModel
    @State private var trim: Span?
    private static let strip: CGFloat = 56, row: CGFloat = 32, gap: CGFloat = 5, handle: CGFloat = 18
    private struct Item: Identifiable { let id: UUID, pick: Pick, start: Double, end: Double, title: String, icon: String, color: Color, row: Int }

    private var items: [Item] {
        let z = m.r.zooms ?? []
        var out = z.map { Item(id: $0.id, pick: .zoom($0.id), start: $0.start, end: $0.end, title: String(format: "%.1f×", $0.scale), icon: "plus.magnifyingglass", color: .accentColor, row: 0) }, ends: [Double] = []
        guard m.r.showStrokes else { return out }
        for s in m.r.strokes.sorted(by: { $0.start < $1.start }) {
            let n = ends.firstIndex { $0 <= s.start } ?? (ends.count < 2 ? ends.count : 1)
            if n < ends.count { ends[n] = max(ends[n], s.end) } else { ends.append(s.end) }
            let icon = switch s.kind { case .arrow: "arrow.up.right"; case .box: "rectangle"; case .spotlight: "circle.dashed"; case .text: "textformat"; case .freehand: "scribble"; case .pulse: "hand.tap" }
            out.append(Item(id: s.id, pick: .mark(s.id), start: s.start, end: s.end, title: s.text ?? "", icon: icon, color: .orange, row: (z.isEmpty ? 0 : 1) + n))
        }
        return out
    }
    var body: some View {
        let items = items, rows = (items.map(\.row).max() ?? -1) + 1, top = CGFloat(rows) * (Self.row + Self.gap)
        GeometryReader { g in
            let w = g.size.width - Self.handle * 2, d = max(m.r.duration, 0.01), x = { (t: Double) in Self.handle + CGFloat(t / d) * w }
            ZStack(alignment: .topLeading) {
                strip(w, d, x).offset(y: top)
                ForEach(items) { i in
                    TouchBlock(title: i.title, icon: i.icon, color: i.color, start: i.start, end: i.end, limit: d, scale: w / d, shortest: i.pick.isZoom ? FocusZoom.shortest : 0.4, fromLeft: i.pick.isZoom, picked: m.pick == i.pick,
                               pick: { m.select(i.pick) }, change: { m.place(i.pick, from: $0, to: $1) }).offset(x: Self.handle, y: CGFloat(i.row) * (Self.row + Self.gap))
                }
                Line(head: m.head, height: top + Self.strip, x: x).allowsHitTesting(false)
            }.coordinateSpace(name: "time")
        }.frame(height: top + Self.strip).animation(.snappy(duration: 0.22), value: rows)
    }
    private func strip(_ w: CGFloat, _ d: Double, _ x: @escaping (Double) -> CGFloat) -> some View {
        let t = trim ?? m.r.trim, on = trim != nil || t.start > 0.01 || t.end < m.r.duration - 0.01, edge = on ? Color.yellow : Color(.systemGray3)
        func dark(_ a: CGFloat, _ b: CGFloat) -> some View { Rectangle().fill(.black.opacity(0.62)).frame(width: max(0, b - a), height: Self.strip).offset(x: a).allowsHitTesting(false) }
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                if m.film.isEmpty { Rectangle().fill(.quaternary) }
                ForEach(m.film.indices, id: \.self) { i in Image(decorative: m.film[i], scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: w / CGFloat(m.film.count), height: Self.strip).clipped() }
            }.frame(width: w, height: Self.strip).offset(x: Self.handle).allowsHitTesting(false)
            ForEach(m.r.allCuts, id: \.self) { dark(x($0.start), x($0.end)) }
            dark(Self.handle, x(t.start)); dark(x(t.end), x(m.r.duration))
            Color.clear.contentShape(Rectangle()).frame(width: w + Self.handle * 2, height: Self.strip)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("time")).onChanged { v in m.scrub(Double((v.location.x - Self.handle) / w) * d) }.onEnded { _ in m.scrubbed() })
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(edge, lineWidth: 3).frame(width: x(t.end) - x(t.start) + Self.handle * 2, height: Self.strip).offset(x: x(t.start) - Self.handle).allowsHitTesting(false)
            grip("chevron.compact.left", edge, on, left: true).offset(x: x(t.start) - Self.handle).gesture(trimming(w, d, start: true)).accessibilityLabel("Trim start")
            grip("chevron.compact.right", edge, on, left: false).offset(x: x(t.end)).gesture(trimming(w, d, start: false)).accessibilityLabel("Trim end")
        }.frame(width: w + Self.handle * 2, height: Self.strip, alignment: .topLeading).clipShape(.rect(cornerRadius: 10, style: .continuous))
    }
    private func grip(_ icon: String, _ c: Color, _ on: Bool, left: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: left ? 10 : 0, bottomLeadingRadius: left ? 10 : 0, bottomTrailingRadius: left ? 0 : 10, topTrailingRadius: left ? 0 : 10, style: .continuous).fill(c)
            .overlay { Image(systemName: icon).fontWeight(.bold).foregroundStyle(on ? Color.black.opacity(0.75) : .primary.opacity(0.7)) }.frame(width: Self.handle, height: Self.strip).contentShape(Rectangle().inset(by: -13))
    }
    private func trimming(_ w: CGFloat, _ d: Double, start: Bool) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("time")).onChanged { v in
            var s = trim ?? m.r.trim
            let t = min(max(Double((v.location.x + (start ? 9 : -9) - Self.handle) / w) * d, 0), d)
            if start { s.start = max(0, min(t, s.end - 0.2)) } else { s.end = max(t, s.start + 0.2) }
            trim = s; m.scrub(start ? s.start : s.end)
        }.onEnded { _ in if let s = trim { m.r.trim = s }; trim = nil; m.scrubbed() }
    }
    private struct Line: View {
        @ObservedObject var head: Playhead
        let height: CGFloat, x: (Double) -> CGFloat
        var body: some View { Capsule().fill(.white).frame(width: 4, height: height + 8).overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.5)).shadow(color: .black.opacity(0.35), radius: 2).offset(x: x(head.time) - 2, y: -4) }
    }
}

/// Tap to pick it. Drag to move it, or an end to change how long it lasts once it is picked.
private struct TouchBlock: View {
    let title: String, icon: String, color: Color, start: Double, end: Double, limit: Double, scale: CGFloat, shortest: Double, fromLeft: Bool, picked: Bool
    let pick: () -> Void, change: (Double, Double) -> Void
    @State private var now: (Double, Double)?
    private enum Part { case left, all, right }
    var body: some View {
        let s = now?.0 ?? start, e = now?.1 ?? end, w = max(22, CGFloat(e - s) * scale)
        HStack(spacing: 5) { Image(systemName: icon).font(.footnote.bold()); if w > 90, !title.isEmpty { Text(title).font(.footnote.weight(.semibold)).lineLimit(1) } }
            .foregroundStyle(.white).padding(.horizontal, 4).frame(width: w, height: 32).background(color.gradient.opacity(picked ? 1 : 0.85), in: .rect(cornerRadius: 9, style: .continuous))
            .overlay { if picked { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white, lineWidth: 2) } }.shadow(color: .black.opacity(picked ? 0.3 : 0), radius: 3, y: 1)
            .contentShape(Rectangle()).gesture(drag(.all)).simultaneousGesture(TapGesture().onEnded { pick() })
            .overlay(alignment: .leading) { if picked, fromLeft { grip(.left).offset(x: -10) } }
            .overlay(alignment: .trailing) { if picked { grip(.right).offset(x: 10) } }
            .offset(x: CGFloat(s) * scale)
            .accessibilityElement().accessibilityLabel(title.isEmpty ? "Mark" : title).accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton).accessibilityAction { pick() }
    }
    private func grip(_ p: Part) -> some View { Capsule().fill(.white).frame(width: 4, height: 16).frame(width: 30, height: 32).contentShape(Rectangle()).gesture(drag(p)) }
    private func drag(_ p: Part) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("time")).onChanged { v in
            let by = Double(v.translation.width / scale)
            switch p {
            case .left: now = (min(max(0, start + by), end - shortest), end)
            case .right: now = (start, max(min(limit, end + by), start + shortest))
            case .all: let s = min(max(0, start + by), max(0, limit - (end - start))); now = (s, s + end - start)
            }
        }.onEnded { _ in if let n = now { change(n.0, n.1); pick() }; now = nil }
    }
}
