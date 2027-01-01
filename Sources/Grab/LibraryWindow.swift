import AppKit
import Carbon.HIToolbox
import QuickLookThumbnailing
import GrabCore
import ServiceManagement
import Speech
import SwiftUI

final class LibraryModel: ObservableObject {
    let library: Library
    @Published var query = ""
    @Published var version = 0
    var open: (Capture) -> Void = { _ in }, pin: (Capture) -> Void = { _ in }, copy: (Capture) -> Void = { _ in }, trash: (Capture) -> Void = { _ in }
    init(_ l: Library) { library = l }
    var results: [Capture] { query.isEmpty ? library.items : library.search(query) }
    /// What was meant, though the words aren't in it.
    var related: [Capture] { library.related(query) }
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
    var body: some View {
        let found = m.results, related = m.related
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !found.isEmpty { grid(found) }
                if !related.isEmpty {
                    if !found.isEmpty { Text("Related").font(.headline).padding(.top, 6) }
                    grid(related)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay {
            if found.isEmpty, related.isEmpty {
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
                    .contentShape(Rectangle()).onTapGesture { m.open(c) }
                    .onDrag { old ? NSItemProvider() : NSItemProvider(contentsOf: url) ?? NSItemProvider() }   // not before the latest changes are in it
                    .contextMenu {
                        Button("Copy") { m.copy(c) }
                        if !c.text.isEmpty { Button("Copy text") { Clipboard.copy(text: c.text) } }
                        if c.kind == .image { Button("Pin to Screen") { m.pin(c) } }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Divider()
                        Button("Move to Trash", role: .destructive) { m.trash(c) }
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
