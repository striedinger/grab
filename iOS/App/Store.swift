import AVFoundation
import ImageIO
import PhotosUI
import GrabCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Store: ObservableObject {
    static let shared = Store()
    let library: Library
    @Published private(set) var items: [Capture] = []
    @Published var path: [UUID] = []
    /// What is being brought in, while that takes a moment.
    @Published private(set) var busy: String?
    @Published var trouble: String?
    /// Changes when a finished file does, so its picture is made again.
    @Published private(set) var versions: [UUID: Int] = [:]
    private let originals: URL
    /// Edited since the finished file was made, such as with private info still to be hidden. Never shared as they are.
    func isStale(_ id: UUID) -> Bool { library.stale.contains(id) }
    func edited(_ id: UUID) { library.markStale(id, true) }
    func finished(_ id: UUID) { library.markStale(id, false); versions[id, default: 0] += 1 }

    private init() {
        // Kept out of the Files app: a finished file may be older than the latest edits.
        let support = URL.applicationSupportDirectory
        library = try! Library(folder: support.appendingPathComponent("captures"), support: support)
        originals = support.appendingPathComponent("originals")
        try? FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        // Where earlier versions kept it.
        for s in UserDefaults.standard.stringArray(forKey: "stale") ?? [] { if let id = UUID(uuidString: s) { library.markStale(id, true) } }
        UserDefaults.standard.removeObject(forKey: "stale")
        items = library.items
        library.onChange = { [weak self] in if let self { items = library.items } }
    }

    func original(_ id: UUID) -> URL { originals.appendingPathComponent("\(id.uuidString).image") }
    private func editsURL(_ id: UUID) -> URL { originals.appendingPathComponent("\(id.uuidString).json") }
    func edits(_ id: UUID) -> ImageEdits { (try? Data(contentsOf: editsURL(id))).flatMap { try? JSONDecoder().decode(ImageEdits.self, from: $0) } ?? ImageEdits() }
    func save(_ e: ImageEdits, _ id: UUID) throws { try JSONEncoder().encode(e).write(to: editsURL(id), options: .atomic) }
    func title(_ id: UUID) -> String { library.item(id).map { ($0.fileName as NSString).deletingPathExtension } ?? "" }

    func delete(_ id: UUID) {
        path.removeAll { $0 == id }
        if let why = library.trash(id) { trouble = library.item(id) == nil ? "Some of its files couldn't be deleted." : "Couldn't delete this. \(why)" }
    }
    /// Recordings that were cut short when iOS ended the app or the battery died.
    func bringBack() async {
        for r in await library.bringBack() {
            do { try await export(r); finished(r.id) } catch { log.error("not finished again: \(error.localizedDescription)") }
        }
    }
    private func export(_ r: Recording, _ p: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let c = library.item(r.id) else { throw MovieError("This recording was deleted.") }
        try await Exporter.export(master: library.masterURL(r.id), recording: r, to: library.url(c), h264: false, fps: Settings.fps, mark: Settings.mark, stamp: Settings.stamp(), place: { try self.library.put($0, for: r.id) }, progress: p)
    }

    // MARK: Bringing things in

    func add(_ picks: [PhotosPickerItem]) async {
        for p in picks {
            busy = "Adding"
            do {
                if p.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    guard let m = try await p.loadTransferable(type: PickedMovie.self) else { throw MovieError("This video couldn't be opened.") }
                    defer { try? FileManager.default.removeItem(at: m.url) }
                    try await add(video: m.url, open: picks.count == 1)
                } else {
                    guard let d = try await p.loadTransferable(type: Data.self) else { throw MovieError("This picture couldn't be opened.") }
                    try await add(image: d, open: picks.count == 1)
                }
            } catch { trouble = error.localizedDescription }
        }
        busy = nil
    }
    func add(file u: URL) async {
        let scoped = u.startAccessingSecurityScopedResource(); defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        busy = "Adding"; defer { busy = nil }
        do {
            if UTType(filenameExtension: u.pathExtension)?.conforms(to: .movie) == true { try await add(video: u, open: true) }
            else { try await add(image: Data(contentsOf: u), open: true) }
            // "Open in" leaves a copy of its own.
            if u.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: u) }
        } catch { trouble = error.localizedDescription }
    }

    private func add(image d: Data, open: Bool) async throws {
        let c0 = Capture(kind: .image, fileName: library.freeName(Library.dateName(), ext: "png"))
        let to = original(c0.id), finished = library.url(c0)
        try await Task.detached {
            guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = Picture.load(s) else { throw MovieError("This picture couldn't be opened.") }
            try d.write(to: to, options: .atomic)
            try Picture.write(i, to: finished)
        }.value
        library.add(c0)
        if open { path = [c0.id] }
        Task { await describe(c0.id) }
    }
    private func add(video u: URL, open: Bool) async throws {
        let id = UUID(), master = library.masterURL(id)
        let a = AVURLAsset(url: u), tracks = try await a.loadTracks(withMediaType: .video), sound = try await a.loadTracks(withMediaType: .audio).count
        guard let v = tracks.first else { throw MovieError("This file has no video.") }
        let turned = try await v.load(.preferredTransform) != .identity
        // Screen recordings are taken as they are. Camera videos carry a rotation, which is worked in.
        guard let e = AVAssetExportSession(asset: a, presetName: turned ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough) else { throw MovieError("This video couldn't be opened.") }
        if turned { e.videoComposition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: a) }
        e.metadataItemFilter = .forSharing()   // not where it was filmed
        try await e.export(to: master, as: .mp4)
        var r = Recording(id: id, duration: try await AVURLAsset(url: master).load(.duration).seconds, hasMic: sound > 0, hasSystemAudio: sound > 1)
        r.startedAt = (try? await a.load(.creationDate)?.load(.dateValue)) ?? nil
        try await add(recording: r, open: open)
    }
    /// Once: videos added by the first version could still say where they were filmed.
    func removePlaces() async {
        guard !UserDefaults.standard.bool(forKey: "placesRemoved") else { return }
        var all = true
        for c in library.items where c.kind == .video {
            for u in [library.masterURL(c.id), library.url(c)] where FileManager.default.fileExists(atPath: u.path) {
                do { try await Self.removePlace(u) } catch { all = false; log.error("place not removed: \(error)") }
            }
        }
        if all { UserDefaults.standard.set(true, forKey: "placesRemoved") }
    }
    private static func removePlace(_ u: URL) async throws {
        let a = AVURLAsset(url: u)
        var items: [AVMetadataItem] = []
        for f in try await a.load(.availableMetadataFormats) { items += try await a.loadMetadata(for: f) }
        guard !items.isEmpty else { return }   // our own recordings carry nothing
        guard let e = AVAssetExportSession(asset: a, presetName: AVAssetExportPresetPassthrough) else { throw MovieError("This video couldn't be opened.") }
        e.metadataItemFilter = .forSharing()
        let new = URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: new) }
        try await e.export(to: new, as: .mp4)
        _ = try FileManager.default.replaceItemAt(u, withItemAt: new)
    }
    /// The recording's master is already in place.
    func add(recording r: Recording, open: Bool) async throws {
        try library.save(r)
        let c = Capture(id: r.id, kind: .video, fileName: library.freeName(Library.dateName(), ext: "mp4"))
        library.add(c); edited(c.id)   // until the file is there
        try await export(r)
        finished(c.id)
        if open { path = [c.id] }
    }

    /// Makes it searchable and gives it a name, on the phone.
    private func describe(_ id: UUID) async {
        let u = original(id)
        let text = await Task.detached { () -> String in
            guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let i = Picture.load(s), let t = try? Privacy.read(i) else { return "" }
            return t.lines.joined(separator: "\n")
        }.value
        guard !text.isEmpty else { return }
        library.update(id) { $0.text = text }
        let was = library.item(id)?.fileName
        if let n = await Naming.suggest(text: Privacy.redact(text), app: nil, isVideo: false), let now = library.item(id)?.fileName, now == was {
            library.rename(id, to: n.title); library.update(id) { $0.summary = n.summary }
        }
    }

    // MARK: Editing a video

    func editor(_ id: UUID) -> EditorModel? {
        guard var r = library.recording(id), FileManager.default.fileExists(atPath: library.masterURL(id).path) else { return nil }
        if r.startedAt == nil { r.startedAt = library.item(id)?.created.addingTimeInterval(-r.duration) }
        let m = EditorModel(r, master: library.masterURL(id)), duration = r.duration, master = library.masterURL(id)
        m.onSave = { [weak self, weak m] r, differs in
            guard let self, library.item(id) != nil else { return }
            if differs { edited(id) }
            library.saveSoon(r) { m?.message = "Couldn't save your edits: \($0.localizedDescription)" }
        }
        m.onScan = { p in try await Privacy.scan(video: master, duration: duration, progress: p) }
        m.onExport = { [weak self] r, p in
            try await self?.export(r, p)
        }
        m.onDone = { [weak self] in self?.finished(id) }
        m.begin()
        if r.words == nil, r.hasMic {
            m.transcribing = "Listening…"
            Task { @MainActor [weak m] in
                do {
                    let w = try await Transcriber.words(in: master)
                    m?.r.words = w
                    m?.transcribing = w.isEmpty ? "Nobody speaks in this video." : nil
                } catch { m?.transcribing = "Couldn't write down what was said. \(error.localizedDescription)" }
            }
        }
        return m
    }
}

/// A video from Photos, copied somewhere that outlives the picker.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { f in
            let to = URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(f.file.pathExtension)")
            try FileManager.default.copyItem(at: f.file, to: to)
            return PickedMovie(url: to)
        }
    }
}
