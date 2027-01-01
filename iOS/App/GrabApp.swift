import AppIntents
import OSLog
import GrabCore
import SwiftUI

let log = Logger(subsystem: "io.github.striedinger.Grab", category: "ios")

@main struct GrabApp: App {
    @StateObject private var store = Store.shared
    @Environment(\.scenePhase) private var phase
    init() {
        Settings.registerDefaults()
        DispatchQueue.global(qos: .utility).async { VideoSettings.warmUp(); Recognizer.prepare() }
        Task { _ = await Privacy.canFindNames() }
    }
    var body: some Scene {
        WindowGroup {
            HomeView(store: store, recorder: Recorder.shared).task { await store.bringBack(); await store.removePlaces() }.onChange(of: phase) { if phase != .active { store.library.flush() } }.onOpenURL { u in if u.isFileURL { Task { await store.add(file: u) } } else { MacLink.shared.open(u) } }
                #if DEBUG
                // For trying it out in the Simulator without going through Photos.
                .task { for f in (ProcessInfo.processInfo.environment["GRAB_ADD"] ?? "").split(separator: ",") { await store.add(file: URL(fileURLWithPath: String(f))) } }
                #endif
        }
    }
}

struct Shortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecordIntent(), phrases: ["Record my screen with \(.applicationName)"], shortTitle: "Record Screen", systemImageName: "record.circle")
    }
}

enum Settings {
    private static let d = UserDefaults.standard
    static func registerDefaults() { d.register(defaults: ["ink": Ink.red.rgb, "markStrength": 0.7]) }
    static let fps = 30
    static func stamp(at t: Date = Date()) -> Stamp {
        Stamp(corner: d.string(forKey: "stampCorner").flatMap(Stamp.Corner.init) ?? .bottomRight, style: d.string(forKey: "stampStyle").flatMap(Stamp.Style.init) ?? .both, date: t)
    }
    static var mark: Watermark? {
        Watermark(text: d.string(forKey: "markText") ?? "", logo: nil, place: d.string(forKey: "markPlace").flatMap(Watermark.Place.init) ?? .everywhere,
                  size: d.string(forKey: "markSize").flatMap(Watermark.Size.init) ?? .medium, strength: d.double(forKey: "markStrength"))
    }
}

enum Clipboard { static func copy(text: String) { UIPasteboard.general.string = text } }
