import AVFoundation
import Foundation

public struct Capture: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case image, video }
    public var id: UUID
    public var kind: Kind
    public var fileName: String
    public var created: Date
    public var app: String?
    public var summary = ""
    public var text = ""
    /// What people might call it; nil until the model has looked at it.
    public var labels: [String]?
    public init(id: UUID = UUID(), kind: Kind, fileName: String, created: Date = Date(), app: String? = nil) {
        self.id = id; self.kind = kind; self.fileName = fileName; self.created = created; self.app = app
    }
}

/// Finished files live in a normal folder. Clean masters, edits and the search
/// index live in Application Support. Main thread only.
public final class Library {
    public let folder: URL, support: URL
    public private(set) var items: [Capture] = []
    public var onChange: () -> Void = {}
    /// A finished file got another name, or its capture was deleted.
    public var onRename: (_ old: URL, _ new: URL) -> Void = { _, _ in }, onTrash: (UUID) -> Void = { _ in }
    /// Changed since the finished file was made, such as with private info still to be hidden.
    public private(set) var stale: Set<UUID> = []

    public init(folder: URL, support: URL) throws {
        self.folder = folder; self.support = support
        for d in [folder, support, support.appendingPathComponent("recordings")] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        if let d = try? Data(contentsOf: indexURL) {
            do { items = try JSONDecoder().decode([Capture].self, from: d) } catch {
                // Keep an unreadable index rather than writing over it.
                try? FileManager.default.moveItem(at: indexURL, to: support.appendingPathComponent("index-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
        if let d = try? Data(contentsOf: staleURL), let s = try? JSONDecoder().decode(Set<UUID>.self, from: d) { stale = s }
    }

    var indexURL: URL { support.appendingPathComponent("index.json") }
    private var staleURL: URL { support.appendingPathComponent("stale.json") }
    public func url(_ c: Capture) -> URL { folder.appendingPathComponent(c.fileName) }
    public func masterURL(_ id: UUID) -> URL { support.appendingPathComponent("recordings/\(id.uuidString).mp4") }
    /// The untouched picture and what was done to it, for pictures added on the iPhone.
    public func originalURL(_ id: UUID) -> URL { support.appendingPathComponent("originals/\(id.uuidString).image") }
    public func editsURL(_ id: UUID) -> URL { support.appendingPathComponent("originals/\(id.uuidString).json") }
    func editURL(_ id: UUID) -> URL { support.appendingPathComponent("recordings/\(id.uuidString).json") }

    public func freeName(_ base: String, ext: String) -> String {
        var name = "\(base).\(ext)", n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { name = "\(base) \(n).\(ext)"; n += 1 }
        return name
    }
    /// A name from another device, without anything that could lead out of the folder.
    public static func safeName(_ s: String) -> String {
        let t = String(s.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
        return t.isEmpty ? dateName() : t
    }
    public static func dateName(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: d)
    }

    /// The list is written behind the scenes, and only its newest version.
    func save() {
        turns.next(); let turn = turns.now, all = items, to = indexURL, turns = turns
        disk.async { if turn == turns.now, let d = try? JSONEncoder().encode(all) { try? d.write(to: to, options: .atomic) } }
        onChange()
    }
    private let disk = DispatchQueue(label: "library", qos: .userInitiated), turns = Turns()
    private final class Turns: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        var now: Int { lock.withLock { n } }
        func next() { lock.withLock { n += 1 } }
    }
    /// Waits until everything is on disk. Before quitting, and when an editor closes.
    public func flush() {
        for (id, w) in waiting { w.timer.cancel(); write(id) }
        disk.sync {}
    }
    public func markStale(_ id: UUID, _ on: Bool) {
        guard on != stale.contains(id) else { return }
        if on { stale.insert(id) } else { stale.remove(id) }
        // At once: a file that must not be shared yet has to stay known as such.
        if let d = try? JSONEncoder().encode(stale) { try? d.write(to: staleURL, options: .atomic) }
        onChange()
    }
    /// Puts a finished file where its capture has it now, which may have another name than when the work began.
    public func put(_ tmp: URL, for id: UUID) throws {
        guard let c = item(id) else { throw CancellationError() }   // deleted meanwhile
        let to = url(c)
        if FileManager.default.fileExists(atPath: to.path) { _ = try FileManager.default.replaceItemAt(to, withItemAt: tmp) } else { try FileManager.default.moveItem(at: tmp, to: to) }
    }
    public func add(_ c: Capture) { items.insert(c, at: 0); save() }
    public func item(_ id: UUID) -> Capture? { items.first { $0.id == id } }
    public func update(_ id: UUID, _ f: (inout Capture) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i]); save()
    }
    /// Renames the file on disk; keeps the old name if that fails.
    @discardableResult public func rename(_ id: UUID, to title: String) -> URL? {
        guard let c = item(id) else { return nil }
        let old = url(c), name = freeName(title, ext: old.pathExtension), new = folder.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: old, to: new) } catch { return old }
        update(id) { $0.fileName = name }
        onRename(old, new)
        return new
    }
    /// Files go to the Trash, so this can be undone from Finder. Returns what to tell the user when something is left.
    @discardableResult public func trash(_ id: UUID) -> String? {
        guard let c = item(id) else { return nil }
        let there = { (u: URL) in FileManager.default.fileExists(atPath: u.path) }
        // The file people know goes first: if that fails, nothing has changed.
        do { if there(url(c)) { try FileManager.default.discard(url(c)) } } catch { return error.localizedDescription }
        waiting[id]?.timer.cancel(); waiting[id] = nil; disk.sync {}
        var left = false
        for u in [masterURL(id), editURL(id), originalURL(id), editsURL(id), VoiceCleaner.url(for: masterURL(id))] where there(u) {
            do { try FileManager.default.discard(u) } catch { left = true }
        }
        items.removeAll { $0.id == id }; save(); markStale(id, false); onTrash(id)
        return left ? "It is no longer in Captures, but a working copy couldn't be removed from \(support.path)." : nil
    }

    public func recording(_ id: UUID) -> Recording? {
        waiting[id]?.r ?? (try? Data(contentsOf: editURL(id))).flatMap { try? JSONDecoder().decode(Recording.self, from: $0) }
    }
    public func save(_ r: Recording) throws {
        waiting[r.id]?.timer.cancel(); waiting[r.id] = nil
        let to = editURL(r.id)
        try disk.sync { try JSONEncoder().encode(r).write(to: to, options: .atomic) }
    }
    /// Notes a recording before it starts, so it can be found again if it is cut short.
    public func begin(_ r: Recording) throws { live.insert(r.id); try save(r) }
    /// Started here and not cut short, so `bringBack` leaves them alone.
    public var live: Set<UUID> = []
    /// Forgets a recording that never started.
    public func drop(_ id: UUID) { live.remove(id); guard item(id) == nil else { return }; try? FileManager.default.removeItem(at: editURL(id)) }
    /// For edits, which come many times a second: written once they pause, without anyone waiting for it.
    public func saveSoon(_ r: Recording, failed: @escaping (Error) -> Void) {
        let id = r.id, t = DispatchWorkItem { [weak self] in self?.write(id) }
        waiting[id]?.timer.cancel(); waiting[id] = Waiting(r: r, timer: t, failed: failed)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: t)
    }
    private struct Waiting { let r: Recording, timer: DispatchWorkItem, failed: (Error) -> Void }
    private var waiting: [UUID: Waiting] = [:]
    private func write(_ id: UUID) {
        guard let w = waiting[id] else { return }
        let r = w.r, to = editURL(id)
        disk.async { [weak self] in
            let e: Error?
            do { try JSONEncoder().encode(r).write(to: to, options: .atomic); e = nil } catch { e = error }
            DispatchQueue.main.async {
                if let e { w.failed(e) }
                if self?.waiting[id]?.timer === w.timer { self?.waiting[id] = nil }
            }
        }
    }

    /// Recordings that were cut short, by a crash or an empty battery. Their movie is good up to the last few seconds.
    @MainActor public func bringBack() async -> [Recording] {
        let fm = FileManager.default, dir = support.appendingPathComponent("recordings")
        var out: [Recording] = []
        for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            guard let id = UUID(uuidString: u.deletingPathExtension().lastPathComponent), item(id) == nil, !live.contains(id), var r = recording(id), r.isUnfinished else { continue }
            let master = masterURL(id)
            guard fm.fileExists(atPath: master.path) else { try? fm.removeItem(at: u); continue }
            guard let d = try? await AVURLAsset(url: master).load(.duration).seconds, d > 0.1, d.isFinite else {
                // Stopped within its first seconds: there is nothing in it.
                try? fm.discard(master); try? fm.removeItem(at: u); continue
            }
            guard item(id) == nil else { continue }   // two were looking at once
            r.duration = d; r.trim = Span(0, d); r.isUnfinished = false; r.masks = nil
            guard (try? save(r)) != nil else { continue }
            add(Capture(id: id, kind: .video, fileName: freeName(Self.dateName(r.startedAt ?? Date()), ext: "mp4"), created: r.startedAt ?? Date()))
            markStale(id, true); out.append(r)
        }
        return out
    }

    public func search(_ q: String) -> [Capture] {
        let terms = q.split(whereSeparator: \.isWhitespace).map(String.init)
        return items.filter { c in
            let hay = [c.fileName, c.summary, c.text, c.app ?? ""].joined(separator: "\n")
            return terms.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
    /// The ones that fit what was meant although the words aren't in them, best first.
    public func related(_ q: String) -> [Capture] {
        guard q.count > 2 else { return [] }
        let found = Set(search(q).map(\.id))
        let all = items.filter { !found.contains($0.id) }.map { ($0, Meaning.fit(q, ($0.labels ?? []) + ($0.summary.isEmpty ? [] : [$0.summary, ($0.fileName as NSString).deletingPathExtension]))) }
        let best = all.map(\.1).max() ?? 0
        return all.filter { $0.1 >= max(Meaning.enough, best * 0.75) }.sorted { $0.1 > $1.1 }.prefix(12).map(\.0)
    }
}
