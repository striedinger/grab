import AVKit
import GrabCore
import SwiftUI
import Translation

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    let tool: Stroke.Kind?, focus: FocusZoom?, onStroke: (Stroke) -> Void, onDone: () -> Void, onFocus: (FocusZoom) -> Void
    /// The player with a drawing sheet exactly over the picture.
    final class Stage: NSView {
        let video = AVPlayerView(), sheet = CanvasView(), frameView = FocusView()
        private var watch: NSKeyValueObservation?
        init(_ p: AVPlayer) {
            super.init(frame: .zero)
            video.player = p; video.controlsStyle = .none
            addSubview(video); addSubview(frameView); addSubview(sheet); sheet.isHidden = true; frameView.isHidden = true
            watch = video.observe(\.videoBounds) { [weak self] _, _ in DispatchQueue.main.async { self?.needsLayout = true } }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() { super.layout(); video.frame = bounds; sheet.frame = video.convert(video.videoBounds, to: self); frameView.frame = sheet.frame }
    }
    func makeNSView(context: Context) -> Stage { Stage(player) }
    func updateNSView(_ v: Stage, context: Context) {
        v.sheet.onStroke = onStroke; v.sheet.onDone = onDone; v.frameView.onChange = onFocus
        if (v.frameView.zoom == nil) != (focus == nil) { v.needsLayout = true }
        v.frameView.zoom = focus
        guard context.coordinator.tool != tool else { return }
        context.coordinator.tool = tool
        if let tool { v.sheet.isHidden = false; v.sheet.use(tool, .once); v.needsLayout = true; v.window?.makeFirstResponder(v.sheet) } else { v.sheet.commitText(); v.sheet.armed = false; v.sheet.isHidden = true }
    }
    final class Memory { var tool: Stroke.Kind? }
    func makeCoordinator() -> Memory { Memory() }
}

struct EditorView: View {
    @ObservedObject var m: EditorModel
    @State private var inspector = true
    @AppStorage("ink") private var rgb = Ink.red.rgb
    private var words: [Word] { m.r.words ?? [] }
    private var pauses: [Span] { TranscriptTools.silences(words: words, duration: m.r.duration) }
    private var fillers: Set<Int> { TranscriptTools.fillerWords(in: words) }

    var body: some View {
        VStack(spacing: 14) {
            PlayerView(player: m.player, tool: m.tool, focus: m.focus, onStroke: { m.draw($0) }, onDone: { m.use(nil) }, onFocus: { m.change($0) })
                .aspectRatio(m.shape, contentMode: .fit).clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 1).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
                .overlay(alignment: .top) { note }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button { m.addZoom() } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "plus.magnifyingglass").font(.system(size: 14, weight: .semibold)).frame(height: 17)
                            Text("Zoom").font(.system(size: 10, weight: .medium))
                        }.frame(width: 62, height: 44).contentShape(Capsule())
                    }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule).help("Zoom in from here, then drag the frame to choose on what")
                    DrawTools(tool: m.tool, pick: { m.use($0) }, custom: true)
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                Button { m.togglePlay() } label: {
                    Image(systemName: m.playing ? "pause.fill" : "play.fill").font(.system(size: 18, weight: .medium)).contentTransition(.symbolEffect(.replace))
                        .frame(width: FilmTimeline.strip, height: FilmTimeline.strip).contentShape(Circle())
                }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).accessibilityLabel(m.playing ? "Pause" : "Play")
                FilmTimeline(m: m)
                TimeLabel(head: m.head, map: m.r.timeMap).frame(height: FilmTimeline.strip)
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 20).frame(minWidth: 560, minHeight: 460)
        .inspector(isPresented: $inspector) { panel.inspectorColumnWidth(min: 260, ideal: 290, max: 380) }
        .toolbar {
            ToolbarItem(placement: .navigation) { Button("Undo", systemImage: "arrow.uturn.backward") { m.undo() }.keyboardShortcut("z").disabled(!m.canUndo) }
            ToolbarItem { Button("Options", systemImage: "sidebar.trailing") { inspector.toggle() }.help(inspector ? "Hide options" : "Show options") }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .confirmationAction) {
                Button { Task { await m.export() } } label: {
                    if let p = m.progress { Text("\(Int(p * 100))%").monospacedDigit() } else { Text(m.copied ? "Copied" : "Copy") }
                }.buttonStyle(.glassProminent).keyboardShortcut("c").disabled(m.progress != nil || m.scanProgress != nil || m.translating).help("Copy the finished video")
            }
        }
        .onAppear { m.watchKeys(true) }.onDisappear { m.watchKeys(false); m.player.pause() }
        .onReceive(Settings.markChanges) { m.watermarkChanged() }
        .task { await Languages.shared.load() }
        .translationTask(m.request) { s in await m.translate(with: s) }
    }
    /// What went wrong, or what to do next, over the picture where the eyes are.
    @ViewBuilder private var note: some View {
        let text = m.message ?? (m.focus != nil ? "Drag the frame to what matters" : nil)
        if let text {
            Label(text, systemImage: m.message != nil ? "exclamationmark.triangle.fill" : "hand.draw").font(.system(size: 12, weight: .medium)).padding(.horizontal, 14).frame(minHeight: 32)
                .glassEffect(.regular, in: .capsule).padding(12).allowsHitTesting(false).transition(.opacity)
        }
    }

    // MARK: Options

    private var panel: some View {
        VStack(spacing: 0) {
            if m.r.hasMic {
                Picker("Options", selection: $m.showsWords) { Text("Picture").tag(false); Text("Words").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.large).padding(.horizontal, 20).padding(.top, 12)
            }
            Form { if !m.showsWords || !m.r.hasMic { picked; effects; sharing } else { voice; transcript; writeUp } }.formStyle(.grouped).scrollContentBackground(.hidden)
        }.animation(.snappy(duration: 0.2), value: m.pick)
    }
    private func row(_ t: String, _ icon: String, _ sub: String? = nil) -> some View {
        Label { VStack(alignment: .leading, spacing: 1) { Text(t); if let sub { Text(sub).font(.caption).foregroundStyle(.secondary) } } } icon: { Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20) }
    }

    /// The zoom or mark picked on the timeline.
    @ViewBuilder private var picked: some View {
        if case .zoom(let id) = m.pick, let z = m.r.zooms?.first(where: { $0.id == id }) {
            Section("Zoom") {
                LabeledContent("Closer") {
                    Slider(value: Binding(get: { z.scale }, set: { var n = z; n.scale = $0; m.change(n) }), in: FocusZoom.scales) { m.hold($0) }.accessibilityLabel("How close")
                    Text(String(format: "%.1f×", z.scale)).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                }
                Button("Delete Zoom", systemImage: "trash", role: .destructive) { m.delete(.zoom(id)) }.buttonStyle(.borderless)
            }
        }
        if case .mark(let id) = m.pick, let i = m.r.strokes.firstIndex(where: { $0.id == id }) {
            Section(DrawTool.all.first { $0.0 == m.r.strokes[i].kind }?.2 ?? "Mark") {
                if m.r.strokes[i].kind != .spotlight {
                    LabeledContent("Color") {
                        HStack(spacing: 6) {
                            ForEach(Ink.all, id: \.0) { name, ink in
                                Button { if let i = m.r.strokes.firstIndex(where: { $0.id == id }) { m.r.strokes[i].color = ink } } label: {
                                    Circle().fill(Color(cgColor: ink.cg)).overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5)).frame(width: 17, height: 17).padding(2.5)
                                        .overlay { if m.r.strokes[i].ink == ink { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                                }.buttonStyle(.plain).help(name).accessibilityLabel(name)
                            }
                        }
                    }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { m.delete(.mark(id)) }.buttonStyle(.borderless)
            }
        }
    }
    @ViewBuilder private var effects: some View {
        if !m.r.strokes.isEmpty || !m.r.clicks.isEmpty || !(m.r.keys ?? []).isEmpty {
            Section("Show") {
                if !m.r.clicks.isEmpty {
                    Toggle(isOn: Binding(get: { m.zoomsToClicks }, set: { m.zoomsToClicks = $0 })) { row("Zoom to clicks", "plus.magnifyingglass") }
                    Toggle(isOn: $m.r.showClicks) { row("Click rings", "cursorarrow.click.2") }
                }
                if !(m.r.keys ?? []).isEmpty { Toggle(isOn: $m.r.showKeys) { row("Keys pressed", "command") } }
                if !m.r.strokes.isEmpty { Toggle(isOn: $m.r.showStrokes) { row("Drawings", "scribble") } }
            }
        }
    }
    @ViewBuilder private var sharing: some View {
        Section("Before You Share") {
            Toggle(isOn: $m.r.isPrivate) { row("Blur private info", "eye.slash", "Names, numbers, IDs and photos") }
            if let p = m.scanProgress { ProgressView(value: p) }
            Toggle(isOn: $m.r.hasWatermark) { row("Watermark", "signature") }
            if m.r.hasWatermark { WatermarkOptions() }
            if m.r.startedAt != nil {
                Toggle(isOn: $m.r.hasStamp) { row("Timestamp", "clock", "Runs like a clock") }
                if m.r.hasStamp { StampOptions() }
            }
        }
    }
    @ViewBuilder private var voice: some View {
        Section("Voice") {
            Toggle(isOn: $m.r.hasCleanVoice) { row("Clean up voice", "waveform", m.cleaning ? "Working…" : "Less noise, even volume") }
            if !(pauses.isEmpty && fillers.isEmpty) {
                Toggle(isOn: Binding(get: { m.r.cuts == pauses && fillers.isSubset(of: m.r.deletedWords) }, set: { on in
                    var r = m.r
                    r.cuts = on ? pauses : []
                    if on { r.deletedWords.formUnion(fillers) } else { r.deletedWords.subtract(fillers) }
                    m.r = r
                })) { row("Remove pauses and ums", "scissors") }
            }
        }
    }
    @ViewBuilder private var transcript: some View {
        if !words.isEmpty {
            Section("Captions") {
                Toggle(isOn: $m.r.showCaptions) { row("Captions", "captions.bubble") }
                if m.r.showCaptions {
                    Picker(selection: Binding(get: { m.captionLanguage }, set: { m.captionLanguage = $0 })) { LanguageChoices(none: "As spoken") } label: {
                        if m.translating { HStack(spacing: 6) { Text("Translating"); ProgressView().controlSize(.small) } } else { row("Language", "translate") }
                    }
                }
            }
            Section {
                FlowLayout {
                    ForEach(words) { w in
                        let gone = m.r.deletedWords.contains(w.id)
                        Text(w.text).strikethrough(gone).foregroundStyle(gone ? .tertiary : .primary).padding(.horizontal, 2.5).padding(.vertical, 2)
                            .contentShape(Rectangle()).onTapGesture { m.tap(w) }
                            .accessibilityAddTraits(.isButton).accessibilityHint(gone ? "Restores this word" : "Cuts this word from the video")
                    }
                }
            } header: { Text("Transcript") } footer: { Text("Click a word to cut it from the video.") }
        } else if let t = m.transcribing {
            Section("Transcript") { HStack { if t.hasSuffix("…") { ProgressView().controlSize(.small) }; Text(t).foregroundStyle(.secondary) } }
        }
    }
    @ViewBuilder private var writeUp: some View {
        if !words.isEmpty, Naming.modelAvailable {
            Section {
                LabeledContent {
                    Menu(m.r.writeUp == nil ? "Write" : "Write Again") { ForEach(WriteUp.Kind.allCases, id: \.self) { k in Button(k.title) { m.writeUp(k) } } }.fixedSize().disabled(m.writing)
                } label: { if m.writing { HStack(spacing: 6) { Text("Writing"); ProgressView().controlSize(.small) } } else { Text("From what you said") } }
                if m.r.writeUp != nil {
                    TextEditor(text: Binding(get: { m.r.writeUp ?? "" }, set: { m.r.writeUp = $0 })).font(.callout).scrollContentBackground(.hidden).frame(height: 190).accessibilityLabel("Write-up")
                    Button(m.writeUpCopied ? "Copied" : "Copy Text", systemImage: "doc.on.doc") { m.copyWriteUp() }
                }
            } header: { Text("Write-Up") }
        }
    }
}
