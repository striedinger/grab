import AVFoundation
import PhotosUI
import GrabCore
import SwiftUI

struct HomeView: View {
    @ObservedObject var store: Store
    @ObservedObject var recorder: Recorder
    @ObservedObject private var link = MacLink.shared
    @State private var picks: [PhotosPickerItem] = []
    @State private var query = ""
    @State private var doomed: Capture?
    @State private var renaming: Capture?
    @State private var name = ""
    private var shown: [Capture] { query.isEmpty ? store.items : store.library.search(query) }

    var body: some View {
        NavigationStack(path: $store.path) {
            Group {
                if store.items.isEmpty { empty } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
                            ForEach(shown) { c in
                                NavigationLink(value: c.id) { Tile(item: c, url: store.library.url(c), version: store.versions[c.id] ?? 0) }.buttonStyle(.plain)
                                    .contextMenu {
                                        if store.isStale(c.id) { Button("Open to Share", systemImage: "square.and.arrow.up") { store.path = [c.id] } } else { ShareLink(item: store.library.url(c)) }
                                        if let mac = link.mac { Button("Send to \(mac.name)", systemImage: "laptopcomputer") { Task { await link.send(c.id) } }.disabled(link.progress != nil) }
                                        Button("Rename", systemImage: "pencil") { name = (c.fileName as NSString).deletingPathExtension; renaming = c }
                                        Button("Delete", systemImage: "trash", role: .destructive) { doomed = c }
                                    }
                            }
                        }.padding(16)
                    }
                    .overlay { if shown.isEmpty { ContentUnavailableView.search(text: query) } }
                    .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Names and text in pictures")
                }
            }
            .navigationTitle("Captures")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { MacButton() } }
            .overlay(alignment: .top) { LinkNote() }
            .navigationDestination(for: UUID.self) { id in
                if store.library.item(id)?.kind == .video { VideoScreen(store: store, id: id) } else { ImageScreen(store: store, id: id) }
            }
            .safeAreaInset(edge: .bottom) { bar }
        }
        .onChange(of: picks) { _, p in guard !p.isEmpty else { return }; picks = []; Task { await store.add(p) } }
        .onReceive(NotificationCenter.default.publisher(for: .record)) { _ in record() }
        .onAppear { if RecordIntent.wanted { record() } }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { c in
            TextField("Name", text: $name)
            Button("Rename") { let n = Naming.clean(name); if !n.isEmpty { store.library.rename(c.id, to: n) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete this capture?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), presenting: doomed) { c in
            Button("Delete", role: .destructive) { store.delete(c.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This can't be undone.") }
        .alert("Connect to \(link.offer?.name ?? "this Mac")?", isPresented: Binding(get: { link.offer != nil }, set: { if !$0 { link.offer = nil } }), presenting: link.offer) { p in
            Button("Connect") { Task { await link.connect(p) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Only connect if you just scanned the code on your own Mac. Captures you send go there with their originals, before anything was hidden.") }
        .alert("Something went wrong", isPresented: Binding(get: { store.trouble != nil }, set: { if !$0 { store.trouble = nil } })) { Button("OK") {} } message: { Text(store.trouble ?? "") }
    }
    private func record() { RecordIntent.wanted = false; recorder.start() }

    private var empty: some View {
        ContentUnavailableView { Label("No Captures Yet", systemImage: "rectangle.dashed") } description: { Text("Add a screenshot or screen recording to mark it up, hide private info and share it.") }
    }
    @ViewBuilder private var bar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if let t = recorder.since {
                    HStack(spacing: 10) {
                        Circle().fill(.red).frame(width: 10, height: 10)
                        Text(t, style: .timer).monospacedDigit().font(.headline)
                    }.padding(.horizontal, 20).frame(height: 52).glassEffect(.regular, in: .capsule)
                    Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill").font(.headline).padding(.horizontal, 10).frame(height: 38) }.buttonStyle(.glassProminent).tint(Color(.sRGB, red: 0.96, green: 0.18, blue: 0.16))
                } else if recorder.saving || store.busy != nil {
                    HStack(spacing: 10) { ProgressView(); Text(recorder.saving ? "Saving" : store.busy ?? "").font(.headline) }.padding(.horizontal, 22).frame(height: 52).glassEffect(.regular, in: .capsule)
                } else {
                    PhotosPicker(selection: $picks, maxSelectionCount: 10, matching: .any(of: [.images, .videos])) { Label("Add", systemImage: "plus").font(.headline).padding(.horizontal, 12).frame(height: 38) }.buttonStyle(.glass)
                    Button { record() } label: { Label("Record", systemImage: "record.circle").font(.headline).padding(.horizontal, 12).frame(height: 38) }.buttonStyle(.glassProminent).tint(Color(.sRGB, red: 0.96, green: 0.18, blue: 0.16))
                }
            }
        }.padding(.bottom, 8)
    }
}

private struct Tile: View {
    let item: Capture, url: URL, version: Int
    @State private var image: UIImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color(.secondarySystemBackground).aspectRatio(0.8, contentMode: .fit)
                .overlay(alignment: .top) { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                .clipShape(.rect(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .bottomTrailing) { if item.kind == .video { Image(systemName: "play.fill").font(.footnote).foregroundStyle(.white).padding(9).background(.black.opacity(0.55), in: .circle).padding(8) } }
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
            Text((item.fileName as NSString).deletingPathExtension).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(item.created, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
        .task(id: "\(version)\(item.fileName)") { image = await Self.small(url, item.kind) }
    }
    private static func small(_ u: URL, _ k: Capture.Kind) async -> UIImage? {
        if k == .video {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.maximumSize = CGSize(width: 600, height: 600)
            return (try? await g.image(at: .zero).image).map(UIImage.init(cgImage:))
        }
        return await Task.detached { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { Picture.load($0, side: 600) }.map(UIImage.init(cgImage:)) }.value
    }
}
