import AppKit
import CoreImage.CIFilterBuiltins
import GrabCore
import SwiftUI

/// The devices that may send captures here, and the code that adds one.
final class PhoneModel: ObservableObject {
    let receiver: Handover.Receiver
    @Published private(set) var peers: [Handover.Peer]
    @Published private(set) var code: NSImage?
    @Published private(set) var added: String?
    @Published private(set) var error: String?
    private let mac: String, vault: Vault

    /// `home` keeps development runs away from the real connections.
    init(support: URL, home: URL?) {
        vault = Vault("devices", file: home?.appendingPathComponent("devices.json"))
        let id = Vault("mac", file: home?.appendingPathComponent("mac.json")), known = id.load(String.self) ?? UUID().uuidString
        mac = known
        peers = vault.load([Handover.Peer].self) ?? []
        receiver = Handover.Receiver(mac: known, folder: support.appendingPathComponent("arriving"))
        receiver.onHello = { [weak self] p in self?.add(p) }
        keepID = { try id.save(known) }
        receiver.allow(peers)
    }
    private var keepID: () throws -> Void = {}

    func showCode() {
        added = nil; error = nil
        let p = Handover.Peer(mac: mac, name: Host.current().localizedName ?? "Mac")
        let f = CIFilter.qrCodeGenerator(); f.message = Data(p.link.absoluteString.utf8); f.correctionLevel = "M"
        guard let o = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)), let i = CIContext().createCGImage(o, from: o.extent) else { error = "Couldn't make a code."; return }
        code = NSImage(cgImage: i, size: .zero)
        receiver.allow(peers, pending: p)
        #if DEBUG
        if ProcessInfo.processInfo.environment["GRAB_HOME"] != nil { print("CODE \(p.link)"); fflush(stdout) }
        #endif
    }
    /// A code only works while it can be seen.
    func hideCode() { code = nil; added = nil; receiver.allow(peers) }
    @MainActor private func add(_ p: Handover.Peer) {
        do { try keepID(); try vault.save(peers + [p]) } catch { self.error = error.localizedDescription; return }
        peers.append(p); code = nil; added = p.name
        // After the answer to the device has gone out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in if code == nil { receiver.allow(peers) } }
    }
    func remove(_ p: Handover.Peer) {
        let left = peers.filter { $0.id != p.id }
        do { try vault.save(left) } catch { self.error = error.localizedDescription; return }
        peers = left; receiver.allow(left, pending: receiver.pending)
    }
}

struct PhoneView: View {
    @ObservedObject var m: PhoneModel
    var body: some View {
        VStack(spacing: 18) {
            if let c = m.code {
                Image(nsImage: c).interpolation(.high).resizable().frame(width: 220, height: 220).padding(14)
                    .background(.white, in: .rect(cornerRadius: 20, style: .continuous)).accessibilityLabel("Connection code")
                VStack(spacing: 5) {
                    Text("Scan with your iPhone").font(.title3.weight(.semibold))
                    Text("Point its Camera at the code and open the link.\nBoth need to be on the same Wi-Fi.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            } else {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(.green).padding(.top, 14)
                VStack(spacing: 5) {
                    Text("Connected to \(m.added ?? "iPhone")").font(.title3.weight(.semibold))
                    Text("On the iPhone, tap Share in a capture and choose this Mac.").foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Button("Connect Another") { m.showCode() }.buttonStyle(.glass)
            }
            if let e = m.error { Text(e).font(.callout).foregroundStyle(.red) }
            if !m.peers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(m.peers) { p in
                        HStack { Label(p.name, systemImage: "iphone"); Spacer(); Button("Disconnect") { m.remove(p) }.controlSize(.small) }.padding(.horizontal, 14).padding(.vertical, 9)
                        if p.id != m.peers.last?.id { Divider().padding(.leading, 14) }
                    }
                }.background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14, style: .continuous))
            }
        }.padding(24).frame(width: 360)
    }
}
