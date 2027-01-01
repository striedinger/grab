import AppKit
import Carbon.HIToolbox
import QuickLookThumbnailing
import GrabCore
import ServiceManagement
import Speech
import SwiftUI

final class LibraryModel: ObservableObject {
    let library: Library
    @Published var query = "" { didSet { if query != oldValue { look() } } }
    @Published var version = 0 { didSet { look() } }
    @Published private(set) var results: [Capture] = []
    /// What was meant, though the words aren't in it.
    @Published private(set) var related: [Capture] = []
    /// Which search the results are for, so "nothing matches" isn't said too early.
    @Published private(set) var answered = ""
    var open: (Capture) -> Void = { _ in }, pin: (Capture) -> Void = { _ in }, copy: (Capture) -> Void = { _ in }, trash: (Capture) -> Void = { _ in }, rename: (Capture, String) -> Void = { _, _ in }
    private var looking: Task<Void, Never>?
    init(_ l: Library) { library = l; results = l.items }
    private func look() {
        looking?.cancel()
        let q = query
        if q.isEmpty { results = library.items; related = []; answered = ""; return }
        looking = Task { @MainActor [weak self, library] in
            let r = await library.find(q)
            guard !Task.isCancelled, let self else { return }
            results = r.found; related = r.related; answered = q
        }
    }
}

struct Thumb: View {
    let url: URL, busy: Bool
    @State private var image: NSImage?
    /// The same file can get another picture, such as when it is blurred.
    private var stamp: String { "\(url.path) \((try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)" }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.6))
            if let i = image { Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous)).padding(7).opacity(busy ? 0.35 : 1) }
            if busy { ProgressView().controlSize(.small) }
        }.frame(height: 120).task(id: stamp) {
            let q = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 220, height: 120), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: q).nsImage
        }
    }
}

struct LibraryView: View {
    @ObservedObject var m: LibraryModel
    /// The one the arrow keys are on.
    @State private var at: UUID?
    @State private var columns = 1
    @State private var renaming: Capture?
    @State private var name = ""
    @FocusState private var focused: Bool
    private var all: [Capture] { m.results + m.related }
    private var current: Capture? { at.flatMap { id in all.first { $0.id == id } } }
    private func move(_ by: Int) {
        let all = all
        guard !all.isEmpty else { return }
        guard let i = all.firstIndex(where: { $0.id == at }) else { at = all[0].id; return }
        if all.indices.contains(i + by) { at = all[i + by].id }
    }
    private func remove(_ c: Capture) {
        let all = all, i = all.firstIndex { $0.id == c.id }
        m.trash(c)
        // On to its neighbor, so several can go one after the other.
        if at == c.id, let i { at = (all.dropFirst(i + 1).first ?? all.prefix(i).last)?.id }
    }
    private func rename(_ c: Capture) { name = (c.fileName as NSString).deletingPathExtension; renaming = c }
    var body: some View {
        let found = m.results, related = m.related
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !found.isEmpty { grid(found) }
                if !related.isEmpty {
                    if !found.isEmpty { Text("Related").font(.headline).padding(.top, 6) }
                    grid(related)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columns = max(1, Int(($0 - 32 + 14) / 214)) }
        }
        .onChange(of: at) { _, id in if let id { scroll.scrollTo(id) } }
        }
        .focusable().focusEffectDisabled().focused($focused).defaultFocus($focused, true)
        .onMoveCommand { d in move(d == .left ? -1 : d == .right ? 1 : d == .up ? -columns : columns) }
        .onKeyPress(.return) { guard let c = current else { return .ignored }; m.open(c); return .handled }
        .onDeleteCommand { if let c = current { remove(c) } }
        .onCommand(#selector(NSText.copy(_:))) { if let c = current { m.copy(c) } }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { c in
            TextField("Name", text: $name)
            Button("Rename") { let n = Naming.clean(name); if !n.isEmpty { m.rename(c, n) } }
            Button("Cancel", role: .cancel) {}
        }
        .overlay {
            if found.isEmpty, related.isEmpty, m.answered == m.query {
                ContentUnavailableView(m.query.isEmpty ? "No captures yet" : "Nothing matches “\(m.query)”", systemImage: "camera.viewfinder",
                                       description: Text(m.query.isEmpty ? "Press \(HotKey.describe(code: Settings.keyCode, mods: Settings.keyMods)) to take one." : "Search covers names, on-screen text, speech and what it was about."))
            }
        }
        .searchable(text: $m.query, prompt: "Search or describe it")
        .frame(minWidth: 520, minHeight: 360)
    }
    private func grid(_ all: [Capture]) -> some View {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                ForEach(all) { c in
                    let url = m.library.url(c), old = m.library.stale.contains(c.id)
                    VStack(alignment: .leading, spacing: 4) {
                        Thumb(url: url, busy: old).overlay(alignment: .bottomTrailing) { if c.kind == .video { Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(.white).frame(width: 26, height: 26).background(.black.opacity(0.55), in: .circle).padding(12) } }
                        Text((c.fileName as NSString).deletingPathExtension).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text(c.summary.isEmpty ? c.created.formatted(date: .abbreviated, time: .shortened) : c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(6).background { if focused, at == c.id { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor.opacity(0.22)) } }.padding(-6)
                    .contentShape(Rectangle()).onTapGesture { at = c.id; m.open(c) }
                    .accessibilityElement(children: .combine).accessibilityLabel("\(c.kind == .video ? "Recording" : "Screenshot"), \((c.fileName as NSString).deletingPathExtension)").accessibilityAddTraits(.isButton)
                    .accessibilityAction { m.open(c) }
                    .onDrag { old ? NSItemProvider() : NSItemProvider(contentsOf: url) ?? NSItemProvider() }   // not before the latest changes are in it
                    .contextMenu {
                        Button("Copy") { m.copy(c) }
                        if !c.text.isEmpty { Button("Copy text") { Clipboard.copy(text: c.text) } }
                        if c.kind == .image { Button("Pin to Screen") { m.pin(c) } }
                        Button("Rename…") { rename(c) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Divider()
                        Button("Move to Trash", role: .destructive) { remove(c) }
                    }
                }
            }
    }
}

// MARK: Settings

final class SettingsModel: ObservableObject {
    @Published var hotkey = HotKey.describe(code: Settings.keyCode, mods: Settings.keyMods)
    @Published var recording = false
    @Published var error: String?
    @Published var locales: [Locale] = []
    var suspend: () -> Void = {}, apply: (Int, Int) -> Bool = { _, _ in true }
    private var monitor: Any?

    func record() {
        recording = true; error = nil; suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            let mods = HotKey.carbon(e.modifierFlags), code = Int(e.keyCode)
            if code == kVK_Escape { finish(Settings.keyCode, Settings.keyMods); return nil }
            let isF = HotKey.keyName(code).hasPrefix("F") && HotKey.keyName(code).count > 1
            guard isF || mods & (cmdKey | controlKey | optionKey) != 0 else { error = "Include ⌘, ⌃ or ⌥."; return nil }
            finish(code, mods); return nil
        }
    }
    /// The window was closed before a new shortcut was typed: the old one works again.
    func cancel() { if recording { finish(Settings.keyCode, Settings.keyMods) } }
    private func finish(_ code: Int, _ mods: Int) {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        recording = false
        if !apply(code, mods) { error = "Another app is using that shortcut." }
        hotkey = HotKey.describe(code: Settings.keyCode, mods: Settings.keyMods)
    }
}

struct SettingsView: View {
    @ObservedObject var m: SettingsModel
    @AppStorage("systemAudio") var systemAudio = false
    @AppStorage("fps60") var fps60 = false
    @AppStorage("cleanVoice") var cleanVoice = true
    @AppStorage("h264") var h264 = false
    @AppStorage("autoName") var autoName = true
    @AppStorage("speechLocale") var speechLocale = ""
    @AppStorage("watermark") var watermark = false
    @AppStorage("stamp") var stamp = false
    @State private var login = SMAppService.mainApp.status == .enabled
    var body: some View {
        Form {
            Section {
                LabeledContent { Button(m.recording ? "Type a shortcut…" : m.hotkey) { if !m.recording { m.record() } } } label: { Text("Capture shortcut"); Text("Opens the capture bar. Press it again to stop a recording.") }
                if let e = m.error { Text(e).font(.caption).foregroundStyle(.red) }
                Toggle("Open at login", isOn: $login).onChange(of: login) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { m.error = error.localizedDescription; login = SMAppService.mainApp.status == .enabled }
                }
            }
            Section("Recording") {
                Toggle("Clean up my voice", isOn: $cleanVoice).help("Removes background noise and evens out your volume, on this Mac")
                Toggle("Include computer sound", isOn: $systemAudio)
                Toggle("Smoother motion (60 fps)", isOn: $fps60)
                Toggle("Compatible with older apps", isOn: $h264)
            }
            Section("Timestamp") {
                Toggle("Add to new captures", isOn: $stamp)
                StampOptions()
            }
            Section {
                WatermarkPreview()
                Toggle("Add to new captures", isOn: $watermark)
                WatermarkOptions()
            } header: { Text("Watermark") }
            Section {
                Toggle("Name captures automatically", isOn: $autoName).disabled(!Naming.modelAvailable)
                Picker("Spoken language", selection: $speechLocale) {
                    Text("Same as Mac").tag("")
                    ForEach(m.locales, id: \.identifier) { l in Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier) }
                }
            } footer: {
                Text(Naming.modelAvailable ? "Names and transcripts are made on this Mac." : "Automatic names need Apple Intelligence, in System Settings.")
            }
        }.formStyle(.grouped).frame(width: 440, height: 640)
        .task { m.locales = await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier } }
    }
}
