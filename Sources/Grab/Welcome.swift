import AppKit
import SwiftUI

/// The first thing people see. It teaches the one shortcut and gets the one permission
/// Grab can't do without, in a single window instead of a pile of system questions.
final class WelcomeModel: ObservableObject {
    @Published var allowed = CGPreflightScreenCaptureAccess()
    /// Settings or the system's own question was opened, so what's left is opening Grab again.
    @Published var asked = false
    let shortcut = HotKey.describe(code: Settings.keyCode, mods: Settings.keyMods)
    var start: () -> Void = {}, reopen: () -> Void = {}

    func allow() {
        // macOS asks only once, with its own way to Settings. After that, go there directly.
        if Settings.askedForScreen { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
        CGRequestScreenCaptureAccess()   // also puts Grab in the list
        Settings.askedForScreen = true; asked = true
    }
}

struct WelcomeView: View {
    @ObservedObject var m: WelcomeModel
    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84).accessibilityHidden(true)
                Text("Welcome to Grab").font(.title.weight(.semibold))
            }
            VStack(alignment: .leading, spacing: 16) {
                step("command", "Press \(m.shortcut)", "From any app. Press it again to stop a recording.")
                step("cursorarrow.motionlines", "Drag, click or hold", "Drag an area, click for the full screen, or hold for a window.")
                step("doc.on.clipboard", "Paste it anywhere", "It’s already copied. Click the preview to edit it.")
            }
            VStack(spacing: 10) {
                if m.allowed {
                    Button { m.start() } label: { Text("Try It").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                } else if m.asked {
                    Text("Turn on Grab under Screen & System Audio Recording, then reopen it.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button { m.reopen() } label: { Text("Reopen Grab").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    Button("Open System Settings") { m.allow() }.buttonStyle(.link)
                } else {
                    Text("macOS needs your OK before Grab can see the screen. Captures stay on this Mac.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button { m.allow() } label: { Text("Allow Screen Recording").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                }
            }.controlSize(.extraLarge)
        }.padding(.horizontal, 36).padding(.top, 8).padding(.bottom, 28).frame(width: 400)
    }
    private func step(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium)).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }
}
