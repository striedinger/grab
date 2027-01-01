import AppKit
import GrabCore
import SwiftUI

final class StripModel: ObservableObject {
    let id: UUID, isVideo: Bool
    @Published var thumbnail: NSImage?
    @Published var title: String
    /// A few words over the picture, only when there is something worth saying.
    @Published var note: String?
    /// How far it has been pushed to the right.
    @Published var shift: CGFloat = 0
    @Published var progress: Double?
    /// Whether to say that it is still being saved: not for the blink most recordings take.
    @Published var showsProgress = true
    @Published var text = ""
    @Published var secrets = 0
    /// Once the file has been handed to another app its name must not change.
    var handedOff = false
    var hovering = false, dragging = false
    var url: () -> URL? = { nil }
    var onEdit: () -> Void = {}, onPin: () -> Void = {}, onRedact: () -> Void = {}, onTrash: () -> Void = {}
    init(id: UUID, isVideo: Bool, title: String) { self.id = id; self.isVideo = isVideo; self.title = title }
}

enum Clipboard {
    /// Change counts let us replace our own content later without touching the user's.
    @discardableResult static func copy(png: Data) -> Int { put { $0.setData(png, forType: .png) } }
    @discardableResult static func copy(file: URL) -> Int { let n = put { $0.writeObjects([file as NSURL]) }; last = (file, n); return n }
    private static var last: (URL, Int)?
    /// A file that is still on the clipboard has another name now.
    static func renamed(_ old: URL, _ new: URL) { if let l = last, l.0 == old, l.1 == count { copy(file: new) } }
    @discardableResult static func copy(text: String) -> Int { put { $0.setString(text, forType: .string) } }
    static var count: Int { NSPasteboard.general.changeCount }
    private static func put(_ f: (NSPasteboard) -> Bool) -> Int {
        #if DEBUG
        if ProcessInfo.processInfo.environment["GRAB_SNAP"] != nil { return 0 }   // leave the real clipboard alone
        #endif
        let p = NSPasteboard.general; p.clearContents(); _ = f(p); return p.changeCount }
}

// MARK: Recording controls

final class HUDModel: ObservableObject {
    @Published var seconds = 0
    @Published var level: Float = 0
    @Published var muted = false
    @Published var tool: Stroke.Kind?
    var hasMic = true
    var onStop: () -> Void = {}, onMute: () -> Void = {}, onTool: (Stroke.Kind?) -> Void = { _ in }
}

struct HUDView: View {
    @ObservedObject var m: HUDModel
    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button { m.onStop() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill")
                        Text("Stop")
                        Text(String(format: "%d:%02d", m.seconds / 60, m.seconds % 60)).monospacedDigit().opacity(0.8)
                    }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 18).frame(height: Chip.height)
                        // Solid: this panel is never active, and inactive glass drops its tint.
                        .background(Color.recording, in: .capsule).contentShape(Capsule())
                }.buttonStyle(.plain).help("Stop and copy the recording").accessibilityLabel("Stop recording")
                if m.hasMic {
                    Chip(title: "Mic", icon: "mic.fill", offIcon: "mic.slash.fill", on: !m.muted, tint: m.level > 0.3 ? .hearing : .accentColor, help: m.muted ? "Unmute" : "Mute") { m.onMute() }
                }
                DrawTools(tool: m.tool) { m.onTool($0) }
            }.padding(20)
        }
    }
}

final class RecordingHUD {
    let model = HUDModel()
    private let panel: OverlayPanel
    private var timer: Timer?
    init(hasMic: Bool, near r: CGRect) {
        model.hasMic = hasMic
        let host = ClickThroughHost(rootView: HUDView(m: model))
        host.sizingOptions = []
        panel = OverlayPanel(frame: Self.place(CGSize(width: 640, height: 84), near: r), level: .statusBar)
        panel.acceptsKey = false
        panel.isMovableByWindowBackground = true
        panel.contentView = host
        panel.orderFrontRegardless()
    }
    /// Below the area when there is room, otherwise inside its bottom edge.
    static func place(_ z: CGSize, near r: CGRect) -> CGRect {
        let area = Geometry.flip(r, primaryHeight: Capturer.primaryHeight)
        let v = (NSScreen.screens.first { $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) } ?? NSScreen.screens[0]).visibleFrame
        let y = area.minY - z.height > v.minY ? area.minY - z.height : max(area.minY, v.minY)
        return CGRect(x: min(max(area.midX - z.width / 2, v.minX), v.maxX - z.width), y: y, width: z.width, height: z.height)
    }
    var frame: CGRect { panel.frame.insetBy(dx: 12, dy: 12) }
    func startClock() {
        let t0 = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [model] _ in
            let s = Int(Date().timeIntervalSince(t0)); if s != model.seconds { model.seconds = s }
        }
    }
    func close() { timer?.invalidate(); panel.close() }
}
