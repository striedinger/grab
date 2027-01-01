import GrabCore
import SwiftUI

/// The Mac this device sends captures to.
@MainActor final class MacLink: ObservableObject {
    static let shared = MacLink()
    @Published private(set) var mac: Handover.Peer?
    /// From a scanned code, waiting for a yes: any link could have opened the app.
    @Published var offer: Handover.Peer?
    @Published private(set) var progress: Double?
    @Published private(set) var note: String?
    private let vault = Vault("mac")
    private init() { mac = vault.load(Handover.Peer.self) }

    func open(_ u: URL) {
        if let p = Handover.Peer(link: u) { offer = p } else { Store.shared.trouble = "This code can't be used. Show a new one on your Mac." }
    }
    func connect(_ p: Handover.Peer) async {
        say("Connecting", stays: true)
        do {
            try await Handover.hello(p, device: UIDevice.current.name)
            try vault.save(p); mac = p
            say("Connected")
        } catch { note = nil; Store.shared.trouble = error.localizedDescription }
    }
    func disconnect() {
        do { try vault.save(Handover.Peer?.none); mac = nil } catch { Store.shared.trouble = error.localizedDescription }
    }

    /// Goes over with everything still changeable: the clean video or the original picture, and what was done to it.
    func send(_ id: UUID) async {
        guard let mac, progress == nil else { return }
        let store = Store.shared
        progress = 0; note = nil
        // A little longer if you leave the app while it sends.
        let app = UIApplication.shared, more = app.beginBackgroundTask(withName: "Send to Mac")
        defer { progress = nil; app.endBackgroundTask(more) }
        do {
            guard var c = store.library.item(id) else { return }
            var parcel: Handover.Parcel; let files: [URL]
            if let r = store.library.recording(id) { parcel = .init(video: c, r); files = [store.library.masterURL(id)] } else {
                if store.isStale(id) {
                    let m = ImageModel(id, store); await m.load()
                    guard await m.finish() != nil else { throw MovieError(m.message ?? "The picture couldn't be finished.") }
                    if let now = store.library.item(id) { c = now }   // named meanwhile
                }
                parcel = .init(picture: c, store.edits(id)); files = [store.library.url(c), store.original(id)]
            }
            parcel.namesChecked = await Privacy.canFindNames()
            try await Handover.send(parcel, files: files, to: mac) { p in Task { @MainActor in if self.progress != nil { self.progress = p } } }
            say("Sent to Mac"); UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch { store.trouble = error.localizedDescription }
    }
    private func say(_ s: String, stays: Bool = false) {
        note = s
        if !stays { Task { try? await Task.sleep(for: .seconds(2.5)); if note == s { note = nil } } }
    }
}

/// Share, or send to the Mac once there is one.
struct ShareButton: View {
    let id: UUID, share: () -> Void
    /// Runs first, so what is sent is up to date.
    var before: () async -> Bool = { true }
    @ObservedObject private var link = MacLink.shared
    @State private var asking = false
    var body: some View {
        Button("Share", systemImage: "square.and.arrow.up") { if link.mac == nil { share() } else { asking = true } }
            .confirmationDialog("Share", isPresented: $asking) {
                Button("Send to \(link.mac?.name ?? "Mac")") { Task { if await before() { await link.send(id) } } }.disabled(link.progress != nil)
                Button("Share…", action: share)
            }
    }
}

/// What the connection is doing, over whatever is on screen.
struct LinkNote: View {
    @ObservedObject private var link = MacLink.shared
    private var words: String? { link.progress.map { "Sending to Mac  \(Int($0 * 100))%" } ?? link.note }
    var body: some View {
        ZStack {
            if let words { Text(words).font(.footnote.weight(.medium)).monospacedDigit().lineLimit(1).padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule).padding(8).transition(.opacity) }
        }.animation(.snappy(duration: 0.2), value: words == nil).allowsHitTesting(false)
    }
}

/// In the corner of the home screen: which Mac it is, or how to connect one.
struct MacButton: View {
    @ObservedObject private var link = MacLink.shared
    @State private var asking = false
    var body: some View {
        Group {
            if let mac = link.mac {
                Menu {
                    Section("Connected to \(mac.name)") { Button("Disconnect", systemImage: "xmark", role: .destructive) { link.disconnect() } }
                } label: { Label("Mac", systemImage: "laptopcomputer") }
            } else { Button("Connect a Mac", systemImage: "laptopcomputer") { asking = true } }
        }
        .sheet(isPresented: $asking) {
            VStack(spacing: 14) {
                Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 48)).foregroundStyle(.tint).padding(.bottom, 4)
                Text("Finish on Your Mac").font(.title2.bold())
                Text("In the menu bar on your Mac, click Grab, then Connect iPhone. Scan the code with the Camera app here.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { asking = false } label: { Text("OK").font(.headline).frame(maxWidth: .infinity).frame(height: 36) }.buttonStyle(.glassProminent).padding(.top, 10)
            }.padding(28).presentationDetents([.height(340)])
        }
    }
}
