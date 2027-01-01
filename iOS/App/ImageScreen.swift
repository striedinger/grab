import GrabCore
import SwiftUI

@MainActor final class ImageModel: ObservableObject {
    enum Tool: Equatable { case mark(Annotation.Tool), crop }
    let id: UUID, store: Store
    @Published private(set) var base: CGImage?          // the original
    @Published private(set) var shown: CGImage?         // with private info hidden
    @Published var e: ImageEdits { didSet { if e != oldValue { edited(oldValue) } } }
    @Published var tool: Tool?
    @Published var draft: Annotation?
    @Published private(set) var checking = false
    @Published private(set) var working = false
    @Published var message: String?
    private var hits: [Privacy.Hit]?, history: [ImageEdits] = [], undoing = false, dirty: Bool, held: ImageEdits?
    var canUndo: Bool { !history.isEmpty }

    init(_ id: UUID, _ store: Store) { self.id = id; self.store = store; e = store.edits(id); dirty = store.isStale(id) }
    func load() async {
        guard base == nil else { return }
        let u = store.original(id)
        base = await Task.detached { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { Picture.load($0) } }.value
        if base == nil { message = "This picture couldn't be opened." }
        if e.isPrivate { await hide() } else { shown = base }
    }
    private func edited(_ old: ImageEdits) {
        dirty = true; store.edited(id)
        if !undoing, held == nil { history.append(old) }
        do { try store.save(e, id) } catch { message = "Couldn't save your edits: \(error.localizedDescription)" }
        if e.isPrivate != old.isPrivate { if e.isPrivate { Task { await hide() } } else { shown = base } }
    }
    func undo() { guard let h = history.popLast() else { return }; undoing = true; e = h; undoing = false }
    /// Everything between these two counts as one change to undo.
    func hold(_ on: Bool) { if on { if held == nil { held = e } } else if let h = held { held = nil; if h != e { history.append(h) } } }
    func marksChanged() { if e.watermark || e.stamp { dirty = true; store.edited(id) } }

    /// Finds private info once; later it is instant.
    private func hide() async {
        guard let b = base, !checking else { return }
        checking = true; defer { checking = false }
        do {
            let known = hits
            let (h, i) = try await Task.detached { () throws -> ([Privacy.Hit], CGImage?) in let h = try known ?? Privacy.scan(b); return (h, h.isEmpty ? b : Privacy.hide(h, in: b)) }.value
            guard let i else { throw MovieError("The picture couldn't be changed.") }
            hits = h
            guard e.isPrivate else { return }
            shown = i
            if h.isEmpty { message = await Privacy.canFindNames() ? "No private info found" : "None found, but names weren't checked" } else { message = nil }
        } catch { e.isPrivate = false; message = "Couldn't check for private info: \(error.localizedDescription)" }
    }

    /// The finished file, up to date.
    func finish() async -> URL? {
        while checking { try? await Task.sleep(for: .milliseconds(50)) }
        guard let c = store.library.item(id), let shown else { return nil }
        guard dirty else { return store.library.url(c) }
        // Never a file that was meant to be private but isn't.
        guard !e.isPrivate || hits != nil else { message = "This picture hasn't been checked for private info yet."; return nil }
        working = true; defer { working = false }
        let e = e, mark = e.watermark ? Settings.mark : nil, stamp = e.stamp ? Settings.stamp(at: c.created) : nil
        do {
            let tmp = URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await Task.detached {
                guard let o = Annotation.render(shown, e.marks, crop: e.crop, mark: mark, stamp: stamp) else { throw MovieError("The picture couldn't be saved.") }
                try Picture.write(o, to: tmp)
            }.value
            guard self.e == e else { return await finish() }   // changed meanwhile
            // It may have been given a name while it was drawn.
            try store.library.put(tmp, for: id)
            dirty = false; store.finished(id); return store.library.item(id).map { store.library.url($0) }
        } catch is CancellationError { return nil
        } catch { message = error.localizedDescription; return nil }
    }
}

struct ImageScreen: View {
    @ObservedObject var store: Store
    @StateObject private var m: ImageModel
    @AppStorage("ink") private var rgb = Ink.red.rgb
    @AppStorage("marker") private var marker = Ink.marker.rgb
    @State private var protecting = false
    @Environment(\.horizontalSizeClass) private var wide
    @State private var share: Shared?
    @State private var typing: CGPoint?
    @State private var words = ""
    private let marks = MarkKey()
    init(store: Store, id: UUID) { self.store = store; _m = StateObject(wrappedValue: ImageModel(id, store)) }

    private static let tools: [(Annotation.Tool, String, String)] = [(.arrow, "arrow.up.right", "Arrow"), (.box, "rectangle", "Box"), (.text, "textformat", "Text"), (.step, "1.circle.fill", "Steps"), (.highlight, "highlighter", "Highlight"), (.pen, "scribble", "Draw"), (.blur, "eye.slash", "Blur"), (.redact, "rectangle.fill", "Black Out")]
    private var ink: Binding<Ink> {
        m.tool == .mark(.highlight) ? Binding(get: { Ink(marker) }, set: { marker = $0.rgb }) : Binding(get: { Ink(rgb) }, set: { rgb = $0.rgb })
    }

    var body: some View {
        ImageCanvas(m: m, ink: ink.wrappedValue, redraw: marks.value) { typing = $0 }
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemGroupedBackground))
            .overlay(alignment: .top) { note }.overlay(alignment: .top) { LinkNote() }
            .safeAreaInset(edge: .bottom) {
                ToolBar(ink: ink) {
                    ForEach(Self.tools, id: \.0) { t, icon, name in ToolButton(title: name, icon: icon, on: m.tool == .mark(t)) { m.tool = m.tool == .mark(t) ? nil : .mark(t) } }
                    ToolButton(title: "Crop", icon: "crop", on: m.tool == .crop) { m.tool = m.tool == .crop ? nil : .crop }
                }.padding(.bottom, 6)
            }
            .ignoresSafeArea(.keyboard)
            .navigationTitle(store.title(m.id)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { m.undo() }.disabled(!m.canUndo)
                    Button("Protect", systemImage: "lock.shield") { protecting = true }
                        .popover(isPresented: wide == .regular ? $protecting : .constant(false)) { options.frame(minWidth: 380, minHeight: 480) }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    ShareButton(id: m.id, share: { Task { if let u = await m.finish() { share = Shared(url: u) } } }, before: { await m.finish() != nil }).buttonStyle(.glassProminent).disabled(m.checking || m.working || m.shown == nil)
                }
            }
            .sheet(isPresented: wide == .regular ? .constant(false) : $protecting) { options.presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)) }
            .sheet(item: $share) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
            .alert("Text", isPresented: Binding(get: { typing != nil }, set: { if !$0 { typing = nil; words = "" } })) {
                TextField("Text", text: $words)
                Button("Cancel", role: .cancel) {}
                Button("Add") { if let p = typing, !words.trimmingCharacters(in: .whitespaces).isEmpty { m.e.marks.append(Annotation(tool: .text, points: [p], text: words, color: Ink(rgb))); m.tool = nil } }
            }
            .task { await m.load() }
            .onChange(of: marks.value) { m.marksChanged() }
            // The finished file always matches what was last seen here.
            .onDisappear { Task { await m.finish() } }
    }
    private var options: some View {
        Form {
            PrivateRows(on: $m.e.isPrivate, working: m.checking)
            Section { Toggle(isOn: $m.e.watermark) { Label("Watermark", systemImage: "signature") }; if m.e.watermark { WatermarkRows() } }
            Section { Toggle(isOn: $m.e.stamp) { Label("Timestamp", systemImage: "clock") }; if m.e.stamp { StampRows() } }
        }
    }
    @ViewBuilder private var note: some View {
        let hint: String? = switch m.tool { case .crop: "Drag over what to keep"; case .mark(.text), .mark(.step): "Tap where it goes"; case .mark: "Drag on the picture"; case nil: nil }
        if let t = m.message ?? (protecting ? nil : hint) {
            Text(t).font(.footnote.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule).padding(8).allowsHitTesting(false)
                .task(id: m.message) { if m.message != nil { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { m.message = nil } } }
        } else if m.checking {
            HStack { ProgressView(); Text("Looking for private info").font(.footnote.weight(.medium)) }.padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule).padding(8)
        }
    }
}

/// The picture with everything on it. With no tool chosen, marks can be dragged, and deleted by holding them.
private struct ImageCanvas: View {
    @ObservedObject var m: ImageModel
    let ink: Ink, redraw: String, onText: (CGPoint) -> Void
    @State private var crop: CGRect?
    @State private var moving: (Int, [CGPoint])?
    @State private var held: Int?
    @State private var over = Overlay()
    @Environment(\.displayScale) private var pixels

    var body: some View {
        GeometryReader { g in
            if let i = m.shown {
                let full = CGRect(x: 0, y: 0, width: i.width, height: i.height), cropping = m.tool == .crop
                let part = cropping ? full : (m.e.crop?.intersection(full) ?? full), k = min(g.size.width / part.width, g.size.height / part.height)
                let size = CGSize(width: part.width * k, height: part.height * k)
                let at = { (p: CGPoint) in CGPoint(x: min(max(p.x / k + part.minX, 0), full.maxX), y: min(max(p.y / k + part.minY, 0), full.maxY)) }
                Canvas { c, _ in
                    c.withCGContext { x in
                        x.saveGState(); x.scaleBy(x: k, y: k); x.translateBy(x: -part.minX, y: -part.minY)
                        x.interpolationQuality = .high
                        Annotation.drawUpright(i, in: full, x)
                        for a in m.e.marks + (m.draft.map { [$0] } ?? []) { a.draw(in: x, base: i) }
                        x.translateBy(x: part.minX, y: part.minY)
                        if let o = over.image(size: part.size, scale: k * pixels, key: redraw, mark: m.e.watermark ? Settings.mark : nil,
                                              stamp: m.e.stamp ? Settings.stamp(at: m.store.library.item(m.id)?.created ?? Date()) : nil) { Annotation.drawUpright(o, in: CGRect(origin: .zero, size: part.size), x) }
                        x.restoreGState()
                    }
                    if cropping, let r = crop ?? m.e.crop {
                        let v = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k)
                        var p = Path(CGRect(origin: .zero, size: size)); p.addRect(v)
                        c.fill(p, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true)); c.stroke(Path(v), with: .color(.white), lineWidth: 2)
                    }
                    if let h = held, m.e.marks.indices.contains(h) {
                        let r = bounds(m.e.marks[h], i), v = CGRect(x: (r.minX - part.minX) * k, y: (r.minY - part.minY) * k, width: r.width * k, height: r.height * k).insetBy(dx: -8, dy: -8)
                        c.stroke(Path(roundedRect: v, cornerRadius: 8), with: .color(.accentColor), lineWidth: 2)
                    }
                }
                .frame(width: size.width, height: size.height).clipShape(.rect(cornerRadius: 10)).shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in drag(at(v.startLocation), at(v.location), i, k) }.onEnded { v in end(at(v.startLocation), at(v.location), i, k) })
                .overlay(alignment: .bottom) {
                    if let h = held, m.tool == nil {
                        Button("Delete", systemImage: "trash", role: .destructive) { if m.e.marks.indices.contains(h) { m.e.marks.remove(at: h) }; held = nil }.buttonStyle(.glass).padding(12)
                    } else if cropping, m.e.crop != nil { Button("Show All") { m.e.crop = nil; m.tool = nil }.buttonStyle(.glass).padding(12) }
                }
                .frame(width: g.size.width, height: g.size.height)
                .accessibilityElement(children: .contain).accessibilityLabel("Picture")
            } else if m.message == nil { ProgressView().frame(width: g.size.width, height: g.size.height) }
        }
        .onChange(of: m.tool) { held = nil; crop = nil; m.draft = nil }
        .onChange(of: m.e.marks.count) { held = nil }
    }
    private func bounds(_ a: Annotation, _ i: CGImage) -> CGRect {
        let u = Annotation.unit(for: CGSize(width: i.width, height: i.height)), p = a.points.first ?? .zero
        switch a.tool {
        case .text: return CGRect(origin: p, size: (a.text as NSString).size(withAttributes: [.font: Annotation.font(u)]))
        case .step: let q = a.points.last ?? p; return CGRect(x: q.x - u * 5.5, y: q.y - u * 5.5, width: u * 11, height: u * 11)
        case .pen: return a.points.dropFirst().reduce(CGRect(origin: p, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        default: return a.rect
        }
    }
    private func drag(_ a: CGPoint, _ b: CGPoint, _ i: CGImage, _ k: CGFloat) {
        switch m.tool {
        case .crop: crop = Geometry.rect(from: a, to: b)
        case .mark(.text): break
        case .mark(let t):
            if t == .pen, var d = m.draft { d.points.append(b); m.draft = d; return }
            let n = m.e.marks.filter { $0.tool == .step }.count + 1
            m.draft = Annotation(tool: t, points: t == .step ? [b] : [a, b], text: t == .step ? "\(n)" : "", color: ink)
        case nil:
            if moving == nil {
                guard let h = m.e.marks.indices.last(where: { bounds(m.e.marks[$0], i).insetBy(dx: -18 / k, dy: -18 / k).contains(a) }) else { held = nil; return }
                moving = (h, m.e.marks[h].points); held = h; m.hold(true)
            }
            if let (h, p) = moving, hypot(b.x - a.x, b.y - a.y) * k > 4, m.e.marks.indices.contains(h) { m.e.marks[h].points = p.map { CGPoint(x: $0.x + b.x - a.x, y: $0.y + b.y - a.y) } }
        }
    }
    private func end(_ a: CGPoint, _ b: CGPoint, _ i: CGImage, _ k: CGFloat) {
        switch m.tool {
        case .crop:
            if let c = crop, c.width * k > 24, c.height * k > 24 { m.e.crop = c.integral; m.tool = nil }
            crop = nil
        case .mark(.text): onText(b)
        case .mark(let t):
            defer { m.draft = nil }
            guard var d = m.draft else { return }
            // A tap points at the spot.
            if t == .arrow, hypot(b.x - a.x, b.y - a.y) * k < 12 { d.points = [CGPoint(x: b.x + 70 / k, y: b.y + 70 / k), b] }
            else if t != .step, t != .pen, t != .arrow, d.rect.width * k < 8 || d.rect.height * k < 4 { return }
            m.e.marks.append(d)
        case nil: moving = nil; m.hold(false)
        }
    }
}

/// The watermark and timestamp as one picture, made the way the finished file is so both look the same. Kept until something about them changes.
private final class Overlay {
    private var key = "", made: CGImage?
    func image(size: CGSize, scale: CGFloat, key settings: String, mark: Watermark?, stamp: Stamp?) -> CGImage? {
        guard mark != nil || stamp != nil else { return nil }
        let k = "\(size)|\(scale)|\(settings)|\(mark != nil)|\(stamp != nil)"
        if k == key { return made }
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: CGFloat(w) / size.width, y: -CGFloat(h) / size.height)
        mark?.draw(in: c, size: size, beside: stamp); stamp?.draw(in: c, size: size)
        key = k; made = c.makeImage(); return made
    }
}
