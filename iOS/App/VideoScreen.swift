import AVFoundation
import GrabCore
import SwiftUI
import Translation

struct VideoScreen: View {
    @ObservedObject var store: Store
    let id: UUID
    @State private var m: EditorModel?
    @State private var looked = false
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()   // something to appear before the video is there
            if let m { VideoEditorView(m: m, title: store.title(id), url: { store.library.item(id).map { store.library.url($0) } }) }
            else if looked { ContentUnavailableView("This recording can't be opened", systemImage: "film") }
        }.onAppear { if !looked { m = store.editor(id); looked = true } }
    }
}

private struct VideoEditorView: View {
    @ObservedObject var m: EditorModel
    let title: String, url: () -> URL?
    @AppStorage("ink") private var rgb = Ink.red.rgb
    @Environment(\.verticalSizeClass) private var tall
    @Environment(\.horizontalSizeClass) private var wide
    @State private var options = false
    @State private var share: Shared?
    private let marks = MarkKey()
    private static let tools: [(Stroke.Kind, String, String)] = [(.arrow, "arrow.up.right", "Arrow"), (.box, "rectangle", "Box"), (.spotlight, "circle.dashed", "Spotlight"), (.text, "textformat", "Text"), (.freehand, "scribble", "Pen")]

    var body: some View {
        // A phone on its side has no room for the controls below.
        let side = tall == .compact, l = side ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 14))
        l {
            Screen(m: m, ink: Ink(rgb)).overlay(alignment: .top) { note }.overlay(alignment: .top) { LinkNote() }.frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 14) {
                HStack {
                    Button { m.togglePlay() } label: { Image(systemName: m.playing ? "pause.fill" : "play.fill").font(.title3).contentTransition(.symbolEffect(.replace)).frame(width: 48, height: 48).contentShape(Circle()) }
                        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).accessibilityLabel(m.playing ? "Pause" : "Play")
                    Spacer()
                    Clock(head: m.head, map: m.r.timeMap)
                }.padding(.horizontal, 16)
                TouchTimeline(m: m).padding(.horizontal, 12)
                bar.padding(.bottom, 8).animation(.snappy(duration: 0.22), value: m.pick)
            }.frame(maxWidth: side ? 420 : .infinity)
        }
        .padding(.top, 8).background(Color(.systemGroupedBackground)).ignoresSafeArea(.keyboard)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward") { m.undo() }.disabled(!m.canUndo)
                Button("Options", systemImage: "slider.horizontal.3") { options = true }
                    .popover(isPresented: wide == .regular ? $options : .constant(false)) { VideoOptions(m: m).frame(minWidth: 380, minHeight: 520) }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                Group {
                    if let p = m.progress { Button {} label: { Text("\(Int(p * 100))%").monospacedDigit() } }
                    else { ShareButton(id: m.r.id, share: { Task { m.player.pause(); await m.export(); if m.copied, let u = url() { share = Shared(url: u) } } }, before: { m.player.pause(); return true }) }
                }.buttonStyle(.glassProminent).disabled(m.progress != nil || m.scanProgress != nil || m.translating)
            }
        }
        .sheet(isPresented: wide == .regular ? .constant(false) : $options) { VideoOptions(m: m).presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)) }
        .sheet(item: $share) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .onChange(of: marks.value) { m.watermarkChanged() }
        .onDisappear { m.player.pause() }
        .task { try? AVAudioSession.sharedInstance().setCategory(.playback); await Languages.shared.load() }
        .translationTask(m.request) { s in await m.translate(with: s) }
    }
    /// The tools, or what can be done with the zoom or mark that is picked.
    @ViewBuilder private var bar: some View {
        if case .zoom(let id) = m.pick, let z = m.r.zooms?.first(where: { $0.id == id }) {
            HStack(spacing: 12) {
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
                Slider(value: Binding(get: { z.scale }, set: { var n = z; n.scale = $0; m.change(n) }), in: FocusZoom.scales) { m.hold($0) }.accessibilityLabel("How close")
                Text(String(format: "%.1f×", z.scale)).monospacedDigit().font(.subheadline).frame(width: 40)
                delete; done
            }.padding(.leading, 18).padding(.trailing, 6).frame(maxWidth: 560).frame(height: 60).glassEffect(.regular, in: .capsule).padding(.horizontal, 12)
        } else if case .mark(let id) = m.pick, let i = m.r.strokes.firstIndex(where: { $0.id == id }) {
            HStack(spacing: 12) {
                Text(Self.tools.first { $0.0 == m.r.strokes[i].kind }?.2 ?? "Mark").font(.headline)
                Spacer()
                if m.r.strokes[i].kind != .spotlight { InkMenu(ink: Binding(get: { m.r.strokes.first { $0.id == id }?.ink ?? .red }, set: { n in if let i = m.r.strokes.firstIndex(where: { $0.id == id }) { m.r.strokes[i].color = n } })) }
                delete; done
            }.padding(.leading, 20).padding(.trailing, 6).frame(maxWidth: 560).frame(height: 60).glassEffect(.regular, in: .capsule).padding(.horizontal, 12)
        } else {
            ToolBar(ink: Binding(get: { Ink(rgb) }, set: { rgb = $0.rgb })) {
                ToolButton(title: "Zoom", icon: "plus.magnifyingglass", on: false) { m.addZoom() }
                ForEach(Self.tools, id: \.0) { k, icon, name in ToolButton(title: name, icon: icon, on: m.tool == k) { m.use(m.tool == k ? nil : k) } }
            }
        }
    }
    private var delete: some View { Button(role: .destructive) { if let p = m.pick { m.delete(p) } } label: { Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("Delete") }
    private var done: some View { Button { m.pick = nil } label: { Image(systemName: "checkmark").fontWeight(.semibold).frame(width: 48, height: 48).contentShape(Circle()) }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("Done") }

    @ViewBuilder private var note: some View {
        if let t = m.message ?? (m.focus != nil ? "Drag to choose" : m.tool == .text ? "Tap where it goes" : m.tool != nil ? "Drag on the picture" : nil) {
            Text(t).font(.footnote.weight(.medium)).lineLimit(1).fixedSize().padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule).padding(8).allowsHitTesting(false)
        } else if let p = m.scanProgress {
            HStack { ProgressView(value: p).frame(width: 60); Text("Looking for private info").font(.footnote.weight(.medium)) }.padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule).padding(8)
        }
    }
}

private struct Clock: View {
    @ObservedObject var head: Playhead
    let map: TimeMap
    private func text(_ s: Double) -> String { let t = Int(max(0, s) * 10); return "\(t / 600):\(String(format: "%02d.%d", t / 10 % 60, t % 10))" }
    var body: some View {
        let now = map.output(at: head.time) ?? map.kept.prefix { $0.end <= head.time }.reduce(0) { $0 + $1.length }
        (Text(text(now)).fontWeight(.semibold) + Text(" / \(text(map.outputDuration))").foregroundStyle(.secondary)).font(.subheadline).monospacedDigit()
    }
}

// MARK: The picture

private struct Screen: View {
    @ObservedObject var m: EditorModel
    let ink: Ink
    @State private var draft: Stroke?
    @State private var typing: CGPoint?
    @State private var words = ""
    var body: some View {
        PlayerLayer(player: m.player).aspectRatio(m.shape, contentMode: .fit)
            .overlay { GeometryReader { g in
                if m.tool != nil {
                    Canvas { c, z in if let d = draft { c.withCGContext { OverlayRenderer.draw(strokes: [d], clicks: [], at: 1, in: $0, size: z) } } }.contentShape(Rectangle()).gesture(drawing(g.size))
                } else if let z = m.focus { FocusFrame(zoom: z, size: g.size, change: { m.change($0) }) }
                else { Color.clear.contentShape(Rectangle()).onTapGesture { m.togglePlay() } }
            } }
            .clipShape(.rect(cornerRadius: 12, style: .continuous)).shadow(color: .black.opacity(0.18), radius: 12, y: 5)
            .alert("Text", isPresented: Binding(get: { typing != nil }, set: { if !$0 { typing = nil; words = "" } })) {
                TextField("Text", text: $words)
                Button("Cancel", role: .cancel) { m.use(nil) }
                Button("Add") { if let p = typing, !words.trimmingCharacters(in: .whitespaces).isEmpty { m.draw(Stroke(kind: .text, points: [p], times: [0], text: words, color: ink)); m.use(nil) } }
            }
    }
    private func drawing(_ z: CGSize) -> some Gesture {
        let box = CGRect(origin: .zero, size: z)
        func n(_ p: CGPoint) -> CGPoint { let q = Geometry.normalize(p, in: box); return CGPoint(x: min(max(q.x, 0), 1), y: min(max(q.y, 0), 1)) }
        return DragGesture(minimumDistance: 0).onChanged { v in
            guard let k = m.tool, k != .text else { return }
            if k == .freehand, var d = draft { d.points.append(n(v.location)); d.times.append(0); draft = d; return }
            draft = Stroke(kind: k, points: [n(v.startLocation), n(v.location)], times: [0, 0], until: 100, color: ink)
        }.onEnded { v in
            guard let k = m.tool else { return }
            if k == .text { typing = n(v.location); return }
            defer { draft = nil }
            guard var d = draft else { return }
            if hypot(v.translation.width, v.translation.height) < 12, k != .freehand {
                guard k == .arrow else { return }
                d.points = [n(CGPoint(x: v.location.x + 60, y: v.location.y + 60)), n(v.location)]
            }
            m.draw(d); let p = m.pick; m.use(nil); m.pick = p
        }
    }
}

private struct PlayerLayer: UIViewRepresentable {
    let player: AVPlayer
    final class V: UIView { override class var layerClass: AnyClass { AVPlayerLayer.self } }
    func makeUIView(context: Context) -> V { let v = V(); (v.layer as! AVPlayerLayer).player = player; v.backgroundColor = .black; return v }
    func updateUIView(_ v: V, context: Context) {}
}

/// What a zoom shows. Drag it to move it, a corner to come closer or go further away.
private struct FocusFrame: View {
    let zoom: FocusZoom, size: CGSize, change: (FocusZoom) -> Void
    @State private var now: CGRect?
    var body: some View {
        let f = now ?? zoom.frame, r = CGRect(x: f.minX * size.width, y: f.minY * size.height, width: f.width * size.width, height: f.height * size.height)
        ZStack(alignment: .topLeading) {
            Path { p in p.addRect(CGRect(origin: .zero, size: size)); p.addRoundedRect(in: r, cornerSize: CGSize(width: 10, height: 10)) }.fill(.black.opacity(0.5), style: FillStyle(eoFill: true)).contentShape(Rectangle())
                .onTapGesture { p in var z = zoom; z.point = Geometry.normalize(p, in: CGRect(origin: .zero, size: size)); z.clicks = nil; change(z) }
            RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 3).contentShape(Rectangle()).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                .gesture(DragGesture(coordinateSpace: .named("focus")).onChanged { v in
                    let o = zoom.frame, s = o.width
                    now = CGRect(x: min(max(o.minX + v.translation.width / size.width, 0), 1 - s), y: min(max(o.minY + v.translation.height / size.height, 0), 1 - s), width: s, height: s)
                }.onEnded { _ in end() })
            ForEach(0..<4) { i in
                let left = i == 0 || i == 3, up = i < 2
                Circle().fill(.white).overlay(Circle().fill(Color.accentColor).padding(4)).frame(width: 18, height: 18).frame(width: 44, height: 44).contentShape(Rectangle())
                    .offset(x: min(max(left ? r.minX : r.maxX, 10), size.width - 10) - 22, y: min(max(up ? r.minY : r.maxY, 10), size.height - 10) - 22)
                    .gesture(DragGesture(coordinateSpace: .named("focus")).onChanged { v in
                        // The opposite corner stays where it is.
                        let o = zoom.frame, dx = v.translation.width / size.width, dy = v.translation.height / size.height, grow = ((left ? -dx : dx) + (up ? -dy : dy)) / 2
                        let room = min(left ? o.maxX : 1 - o.minX, up ? o.maxY : 1 - o.minY), s = min(max(o.width + grow, 1 / FocusZoom.scales.upperBound), min(room, 1 / FocusZoom.scales.lowerBound))
                        now = CGRect(x: left ? o.maxX - s : o.minX, y: up ? o.maxY - s : o.minY, width: s, height: s)
                    }.onEnded { _ in end() })
            }
        }.coordinateSpace(name: "focus").accessibilityElement().accessibilityLabel("Zoom frame")
    }
    private func end() { if let n = now { var z = zoom; z.frame = n; change(z) }; now = nil }
}

// MARK: Options

private struct VideoOptions: View {
    @ObservedObject var m: EditorModel
    @Environment(\.dismiss) private var dismiss
    private var words: [Word] { m.r.words ?? [] }
    private var pauses: [Span] { TranscriptTools.silences(words: words, duration: m.r.duration) }
    private var fillers: Set<Int> { TranscriptTools.fillerWords(in: words) }
    var body: some View {
        NavigationStack {
            Form { if m.showsWords, m.r.hasMic { spoken } else { picture } }
                .navigationTitle("Options").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if m.r.hasMic { ToolbarItem(placement: .principal) { Picker("Options", selection: $m.showsWords) { Text("Picture").tag(false); Text("Words").tag(true) }.pickerStyle(.segmented).frame(width: 210) } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
                }
        }
    }
    @ViewBuilder private var picture: some View {
        PrivateRows(on: $m.r.isPrivate, working: m.scanProgress != nil)
        Section { Toggle(isOn: $m.r.hasWatermark) { Label("Watermark", systemImage: "signature") }; if m.r.hasWatermark { WatermarkRows() } }
        if m.r.startedAt != nil { Section { Toggle(isOn: $m.r.hasStamp) { Label("Timestamp", systemImage: "clock") }; if m.r.hasStamp { StampRows() } } }
        if !m.r.strokes.isEmpty { Section { Toggle(isOn: $m.r.showStrokes) { Label("Drawings", systemImage: "scribble") } } }
    }
    @ViewBuilder private var spoken: some View {
        Section {
            Toggle(isOn: $m.r.hasCleanVoice) { Label("Clean up voice", systemImage: "waveform"); Text(m.cleaning ? "Working…" : "Less noise, even volume") }
            if !(pauses.isEmpty && fillers.isEmpty) {
                Toggle(isOn: Binding(get: { m.r.cuts == pauses && fillers.isSubset(of: m.r.deletedWords) }, set: { on in
                    var r = m.r
                    r.cuts = on ? pauses : []
                    if on { r.deletedWords.formUnion(fillers) } else { r.deletedWords.subtract(fillers) }
                    m.r = r
                })) { Label("Remove pauses and ums", systemImage: "scissors") }
            }
        }
        if !words.isEmpty {
            Section {
                Toggle(isOn: $m.r.showCaptions) { Label("Captions", systemImage: "captions.bubble") }
                if m.r.showCaptions {
                    Picker(selection: Binding(get: { m.captionLanguage }, set: { m.captionLanguage = $0 })) { LanguageChoices(none: "As spoken") } label: { if m.translating { HStack { Text("Translating"); ProgressView() } } else { Label("Language", systemImage: "translate") } }
                }
            }
            Section {
                FlowLayout { ForEach(words) { w in
                    let gone = m.r.deletedWords.contains(w.id)
                    Text(w.text).strikethrough(gone).foregroundStyle(gone ? .tertiary : .primary).padding(.horizontal, 3).padding(.vertical, 5).contentShape(Rectangle()).onTapGesture { m.tap(w) }
                        .accessibilityAddTraits(.isButton).accessibilityHint(gone ? "Restores this word" : "Cuts this word from the video")
                } }
            } header: { Text("Transcript") } footer: { Text("Tap a word to cut it from the video.") }
        } else if let t = m.transcribing { Section("Transcript") { HStack { if t.hasSuffix("…") { ProgressView() }; Text(t).foregroundStyle(.secondary) } } }
    }
}
