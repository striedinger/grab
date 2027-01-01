import AppIntents

/// Opens the app with the recording picker up: from Control Center, the Action button, Siri or Shortcuts.
struct RecordIntent: AppIntent {
    static let title: LocalizedStringResource = "Record Screen"
    static let description = IntentDescription("Opens Grab, ready to record your screen.")
    static let supportedModes: IntentModes = .foreground
    /// Kept until the app has a window to show the picker in.
    @MainActor static var wanted = false
    @MainActor func perform() async throws -> some IntentResult {
        Self.wanted = true
        NotificationCenter.default.post(name: .record, object: nil)
        return .result()
    }
}
extension Notification.Name { static let record = Notification.Name("record") }
