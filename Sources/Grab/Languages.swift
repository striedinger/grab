import GrabCore
import SwiftUI
import Translation

/// The languages the system can translate to, yours first. Loaded once.
final class Languages: ObservableObject {
    static let shared = Languages()
    @Published private(set) var all: [Locale.Language] = []
    @MainActor func load() async { if all.isEmpty { all = await Translator.languages() } }
}

/// Picks a language, or none to leave things as they are.
struct LanguageChoices: View {
    let none: String
    @ObservedObject private var languages = Languages.shared
    var body: some View {
        Text(none).tag(String?.none)
        Divider()
        ForEach(languages.all, id: \.minimalIdentifier) { l in Text(Translator.name(l)).tag(String?.some(l.minimalIdentifier)) }
    }
}

enum TranslationTrouble {
    static func words(_ e: Error, to l: String) -> String {
        let name = Translator.name(Locale.Language(identifier: l))
        if TranslationError.nothingToTranslate ~= e { return "There is no text to translate" }
        if TranslationError.unsupportedLanguagePairing ~= e { return "This can't be translated to \(name)" }
        if TranslationError.unableToIdentifyLanguage ~= e { return "Couldn't tell what language this is" }
        return "Couldn't translate to \(name)"
    }
}
