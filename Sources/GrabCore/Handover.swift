import Foundation
import ImageIO
import Network
import Security
import UniformTypeIdentifiers

/// What was done to a picture. The original stays as it was.
public struct ImageEdits: Codable, Equatable, Sendable {
    public var marks: [Annotation] = [], crop: CGRect?, isPrivate = false, watermark = false, stamp = false
    /// What the text was translated to, on the Mac.
    public var language: String?
    /// The original is a capture of this Mac, drawn on at its own size however large.
    public var isFullSize: Bool?
    public init() {}
}

/// Sends captures from the iPhone to the Mac, straight over the local network.
///
/// The Mac shows a code with a random 256-bit key and the iPhone scans it. Everything after that
/// is encrypted with the key, and neither side talks to anyone who doesn't have it. The Mac
/// listens only while a device is connected or the code is on screen.
public enum Handover {
    static let service = "_grab-mac._tcp"
    public static let scheme = "grab-app"

    /// One iPhone and one Mac that know each other.
    public struct Peer: Codable, Equatable, Identifiable, Sendable {
        public var id: String, mac: String, key: Data, name: String
        /// A new one, to be shown as a code by the Mac called `name`.
        public init(mac: String, name: String) {
            id = UUID().uuidString; self.mac = mac; self.name = name
            key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })   // the system's secure generator
        }
        public var link: URL {
            var c = URLComponents(); c.scheme = Handover.scheme; c.host = "connect"
            let k = key.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            c.queryItems = [.init(name: "m", value: mac), .init(name: "i", value: id), .init(name: "k", value: k), .init(name: "n", value: name)]
            return c.url!
        }
        public init?(link: URL) {
            guard link.scheme == Handover.scheme, link.host == "connect", let q = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
            func v(_ n: String) -> String { q.first { $0.name == n }?.value ?? "" }
            guard UUID(uuidString: v("i")) != nil, UUID(uuidString: v("m")) != nil, !v("n").isEmpty,
                  let k = Data(base64Encoded: v("k").replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")), k.count == 32 else { return nil }
            id = v("i"); mac = v("m"); key = k; name = String(v("n").prefix(60))
        }
    }

    /// One capture. A video comes as its clean master, a picture as the finished one and the original.
    public struct Parcel: Codable, Sendable {
        public var capture: Capture, recording: Recording?, edits: ImageEdits?
        /// Whether the sender could recognise names. If not, what it blurred has to be blurred again.
        public var namesChecked = true
        public var needsBlur: Bool { !namesChecked && (recording?.isPrivate ?? edits?.isPrivate ?? false) }
        var sizes: [Int64] = []
        public init(video c: Capture, _ r: Recording) { capture = c; recording = r }
        public init(picture c: Capture, _ e: ImageEdits) { capture = c; edits = e }
        var isWhole: Bool {
            sizes.allSatisfy { $0 > 0 } && (capture.kind == .video ? recording != nil && sizes.count == 1 : edits != nil && sizes.count == 2)
        }
    }
    struct Request: Codable { var peer: String, device: String? = nil, parcel: Parcel? = nil }
    struct Reply: Codable { var ok: Bool, words: String? = nil }

    static func parameters(_ peers: [Peer]) -> NWParameters {
        let tls = NWProtocolTLS.Options(), o = tls.securityProtocolOptions
        func d(_ x: Data) -> __DispatchData { x.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData }
        for p in peers { sec_protocol_options_add_pre_shared_key(o, d(p.key), d(Data(p.id.utf8))) }
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12); sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
        let tcp = NWProtocolTCP.Options(); tcp.enableKeepalive = true; tcp.keepaliveIdle = 10
        return NWParameters(tls: tls, tcp: tcp)
    }

    // MARK: Sending, on the iPhone

    /// Tells the Mac that its code was scanned.
    public static func hello(_ p: Peer, device: String) async throws { try await talk(p, Request(peer: p.id, device: device), []) { _ in } }
    /// Returns once the Mac has saved it.
    public static func send(_ parcel: Parcel, files: [URL], to p: Peer, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        var parcel = parcel
        parcel.sizes = try files.map { Int64(try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        guard parcel.isWhole else { throw MovieError("This capture's files are missing.") }
        try await talk(p, Request(peer: p.id, parcel: parcel), files, progress)
    }
    private static func talk(_ p: Peer, _ r: Request, _ files: [URL], _ progress: @escaping @Sendable (Double) -> Void) async throws {
        // Looked for first: a Mac that turns this device away gives no other sign than never connecting.
        let line = Line(NWConnection(to: try await find(p), using: parameters([p])))
        defer { line.close() }
        do { try await line.open(within: 6) } catch { throw MovieError("\(p.name) is there, but didn't accept this device. Connect again with a new code.") }
        do {
            try await line.send(message: r)
            let total = Double(max(1, r.parcel?.sizes.reduce(0, +) ?? 0)); var done = 0.0
            for (f, size) in zip(files, r.parcel?.sizes ?? []) {
                let h = try FileHandle(forReadingFrom: f); defer { try? h.close() }
                var left = Int(size)
                while left > 0 {
                    guard let d = try h.read(upToCount: min(left, Line.chunk)), !d.isEmpty else { throw MovieError("This capture's files changed while sending.") }
                    try await line.send(d); left -= d.count; done += Double(d.count); progress(done / total)
                }
            }
            let a = try await line.message(Reply.self, limit: 1 << 16)
            guard a.ok else { throw MovieError(a.words ?? "\(p.name) couldn't save it.") }
        } catch let e as NWError { throw MovieError("The connection to \(p.name) was lost. (\(e.localizedDescription))") }
    }

    private static func find(_ p: Peer) async throws -> NWEndpoint {
        let b = NWBrowser(for: .bonjour(type: service, domain: nil), using: .tcp), q = DispatchQueue(label: "handover.find"), once = Once()
        defer { b.cancel() }
        return try await withCheckedThrowingContinuation { k in
            let end: @Sendable (Result<NWEndpoint, Error>) -> Void = { r in if once.first() { k.resume(with: r) } }
            b.browseResultsChangedHandler = { all, _ in
                for r in all { if case .service(let n, _, _, _) = r.endpoint, n == p.mac { end(.success(r.endpoint)) } }
            }
            b.stateUpdateHandler = { s in
                switch s {
                case .waiting(.dns(let n)) where n == -65570, .failed(.dns(let n)) where n == -65570:
                    end(.failure(MovieError("Allow Local Network for Grab in Settings, under Privacy & Security.")))
                case .failed(let e): end(.failure(e))
                default: break
                }
            }
            q.asyncAfter(deadline: .now() + 10) { end(.failure(MovieError("\(p.name) wasn't found. Check that Grab is open on it and that both are on the same Wi-Fi."))) }
            b.start(queue: q)
        }
    }

    // MARK: Receiving, on the Mac

    /// Use from the main thread.
    public final class Receiver: @unchecked Sendable {
        /// Devices that may send, and the one whose code is on screen.
        public private(set) var peers: [Peer] = [], pending: Peer?
        public var onHello: @MainActor (Peer) -> Void = { _ in }
        /// Must have moved the files somewhere by the time it returns.
        public var onParcel: @MainActor (Parcel, [URL]) throws -> Void = { _, _ in }
        /// Whether others can find this Mac now.
        public private(set) var isReady = false
        private let mac: String, folder: URL, queue = DispatchQueue(label: "handover")
        private var listener: NWListener?, closing = false, open = 0

        /// `mac` is this Mac's own id, a UUID. Files arrive in `folder`, which is emptied first.
        public init(mac: String, folder: URL) { self.mac = mac; self.folder = folder; try? FileManager.default.removeItem(at: folder) }

        public func allow(_ p: [Peer], pending q: Peer? = nil) {
            guard p != peers || q != pending || (listener == nil && !(p.isEmpty && q == nil)) else { return }
            peers = p; pending = q; restart()
        }
        private func restart() {
            isReady = false
            // The name has to be free again first, or Bonjour picks another one.
            if let l = listener {
                listener = nil; closing = true
                l.stateUpdateHandler = { [weak self] s in if case .cancelled = s { DispatchQueue.main.async { self?.closing = false; self?.begin() } } }
                l.cancel()
            } else { begin() }
        }
        private func begin() {
            let all = peers + (pending.map { [$0] } ?? [])
            guard listener == nil, !closing, !all.isEmpty, let l = try? NWListener(using: Handover.parameters(all)) else { return }
            listener = l
            l.service = .init(name: mac, type: Handover.service)
            l.service?.noAutoRename = true   // the iPhone looks for exactly this name
            l.serviceRegistrationUpdateHandler = { [weak self, weak l] c in if case .add = c { DispatchQueue.main.async { if let self, self.listener === l { self.isReady = true } } } }
            l.stateUpdateHandler = { [weak self, weak l] s in
                guard case .failed = s else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if let self, self.listener === l { self.restart() } }
            }
            l.newConnectionHandler = { [weak self] c in
                guard let self else { c.cancel(); return }
                DispatchQueue.main.async {
                    guard self.open < 4 else { c.cancel(); return }
                    self.open += 1
                    Task { await self.serve(c); await MainActor.run { self.open -= 1 } }
                }
            }
            l.start(queue: queue)
        }

        private func serve(_ c: NWConnection) async {
            let line = Line(c), box = folder.appendingPathComponent(UUID().uuidString)
            defer { line.close(); try? FileManager.default.removeItem(at: box) }
            do {
                try await line.open(within: 10)
                let r = try await line.message(Request.self, limit: 64 << 20)
                do {
                    if let p = r.parcel { try await take(p, line, box) } else { try await greet(r) }
                } catch let e as NWError { throw e } catch {
                    try await line.send(message: Reply(ok: false, words: error.localizedDescription)); await line.finish(); return
                }
                try await line.send(message: Reply(ok: true)); await line.finish()
            } catch {}   // the other side sees the same and says so
        }
        @MainActor private func greet(_ r: Request) throws {
            guard var p = pending, p.id == r.peer else { throw MovieError("This code is no longer valid. Show a new one on the Mac.") }
            p.name = String((r.device ?? "iPhone").prefix(60))
            onHello(p)
        }
        private func take(_ p: Parcel, _ line: Line, _ box: URL) async throws {
            guard p.isWhole else { throw MovieError("This capture is incomplete.") }
            try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
            let need = p.sizes.reduce(Int64(0)) { $0.addingReportingOverflow($1).overflow ? .max : $0 + $1 }
            if let free = try box.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, need > free - 500_000_000 {
                throw MovieError("There isn't enough space on the Mac.")
            }
            var files: [URL] = []
            for (i, size) in p.sizes.enumerated() {
                let u = box.appendingPathComponent("\(i)")
                guard FileManager.default.createFile(atPath: u.path, contents: nil) else { throw MovieError("The Mac couldn't save it.") }
                let h = try FileHandle(forWritingTo: u); defer { try? h.close() }
                var left = size
                while left > 0 { let d = try await line.read(upTo: Int(min(left, Int64(Line.chunk)))); try h.write(contentsOf: d); left -= Int64(d.count) }
                files.append(u)
            }
            let all = files
            try await MainActor.run { try self.onParcel(p, all) }
        }
    }
}

/// A connection, with waiting that always ends.
private final class Line: @unchecked Sendable {
    static let chunk = 1 << 20
    private let c: NWConnection, queue = DispatchQueue(label: "handover.line")
    init(_ c: NWConnection) { self.c = c }
    func close() { c.cancel() }

    /// Runs one step, and gives up on the connection when nothing happens for too long.
    private func step<T: Sendable>(_ seconds: Double, _ f: (@escaping @Sendable (Result<T, Error>) -> Void) -> Void) async throws -> T {
        let late = DispatchWorkItem { [c] in c.cancel() }
        queue.asyncAfter(deadline: .now() + seconds, execute: late); defer { late.cancel() }
        return try await withCheckedThrowingContinuation { k in f { k.resume(with: $0) } }
    }
    func open(within s: Double) async throws {
        let once = Once()
        try await step(s) { (done: @escaping @Sendable (Result<Void, Error>) -> Void) in
            let end: @Sendable (Result<Void, Error>) -> Void = { r in if once.first() { done(r) } }
            c.stateUpdateHandler = { s in
                switch s {
                case .ready: end(.success(()))
                case .failed(let e): end(.failure(e))
                case .cancelled: end(.failure(NWError.posix(.ETIMEDOUT)))
                default: break
                }
            }
            c.start(queue: queue)
        }
    }
    func send(_ d: Data) async throws {
        try await step(30) { (done: @escaping @Sendable (Result<Void, Error>) -> Void) in c.send(content: d, completion: .contentProcessed { e in done(e.map { .failure($0) } ?? .success(())) }) }
    }
    /// Lets what was sent get there before closing.
    func finish() async {
        _ = try? await step(5) { (done: @escaping @Sendable (Result<Void, Error>) -> Void) in c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in done(.success(())) }) }
        _ = try? await read(upTo: 1, within: 5)   // ends when the other side hangs up
    }
    func read(upTo n: Int, exactly: Bool = false, within s: Double = 30) async throws -> Data {
        try await step(s) { done in
            c.receive(minimumIncompleteLength: exactly ? n : 1, maximumLength: n) { d, _, _, e in
                if let d, exactly ? d.count == n : !d.isEmpty { done(.success(d)) } else { done(.failure(e ?? NWError.posix(.ECONNRESET))) }
            }
        }
    }
    func send<T: Encodable>(message m: T) async throws {
        let d = try JSONEncoder().encode(m)
        try await send(withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d)
    }
    func message<T: Decodable>(_ t: T.Type, limit: Int) async throws -> T {
        let n = try await read(upTo: 4, exactly: true).reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, n <= limit else { throw NWError.posix(.EBADMSG) }
        var d = Data()
        while d.count < n { d += try await read(upTo: min(n - d.count, Self.chunk)) }
        do { return try JSONDecoder().decode(t, from: d) } catch { throw NWError.posix(.EBADMSG) }
    }
}
private final class Once: @unchecked Sendable {
    private let l = NSLock(); private var done = false
    func first() -> Bool { l.withLock { defer { done = true }; return !done } }
}

/// Small secrets in the keychain. They stay on this device and are never synced.
public struct Vault {
    private let account: String, file: URL?
    /// With a file, that is used instead: for trying things out without touching the real ones.
    public init(_ account: String, file: URL? = nil) { self.account = account; self.file = file }
    private var query: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.striedinger.Grab.handover", kSecAttrAccount: account] }
    public func load<T: Decodable>(_ t: T.Type) -> T? {
        var d: Data?
        if let file { d = try? Data(contentsOf: file) } else {
            var out: CFTypeRef?
            if SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &out) == errSecSuccess { d = out as? Data }
        }
        return d.flatMap { try? JSONDecoder().decode(t, from: $0) }
    }
    public func save<T: Encodable>(_ v: T?) throws {
        let d = try v.map { try JSONEncoder().encode($0) }
        if let file { if let d { try d.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }; return }
        guard let d else { SecItemDelete(query as CFDictionary); return }
        var s = SecItemUpdate(query as CFDictionary, [kSecValueData: d] as CFDictionary)
        if s == errSecItemNotFound { s = SecItemAdd(query.merging([kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil) }
        guard s == errSecSuccess else { throw MovieError("The keychain couldn't save the connection. (\(s))") }
    }
}

public enum Picture {
    /// Upright, in full size up to what a phone can comfortably draw on. Marks are placed on this, so both apps use it.
    public static func load(_ s: CGImageSource, side: Int = 6000) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    public static func write(_ i: CGImage, to u: URL) throws {
        let d = NSMutableData()
        guard let o = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { throw MovieError("The picture couldn't be saved.") }
        CGImageDestinationAddImage(o, i, nil)
        guard CGImageDestinationFinalize(o) else { throw MovieError("The picture couldn't be saved.") }
        try (d as Data).write(to: u, options: .atomic)
    }
}
