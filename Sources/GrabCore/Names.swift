import Foundation
import NaturalLanguage

/// Finds people's names in screen text. The system's name model expects sentences, and most
/// text on a screen isn't one, so each run of capitalised words is put into a sentence first.
enum Names {
    private static func works() -> Bool { let t = "I talked to my friend John Smith yesterday."; return !tagged(t, in: t.startIndex..<t.endIndex).isEmpty }
    /// Whether names can be told apart here. The model is always on a Mac; an iPhone may have to fetch it first.
    static func prepare() async -> Bool {
        if works() { return true }
        let got = try? await NLTagger.requestAssets(for: .english, tagScheme: .nameType)
        guard got == .available, works() else { return false }
        lock.withLock { seen = [:] }   // looked up without the model
        return true
    }
    private static let run = try! NSRegularExpression(pattern: #"\p{Lu}[\p{L}\p{M}'’]*(?:-\p{L}[\p{L}\p{M}'’]*)*(?:\s(?:(?:de|del|la|van|von|der|den|da|dos|bin|al|el|y)\s){0,2}\p{Lu}[\p{L}\p{M}'’]*\.?(?:-\p{L}[\p{L}\p{M}'’]*)*){0,3}"#)
    private static let frames = [("Please email ", " about her meeting."), ("I talked to my friend ", " yesterday.")]
    /// Words that people's names share with buttons, titles and prose.
    private static let common: Set<String> = ["will", "mark", "may", "grant", "grace", "rose", "bill", "art", "frank", "hope", "faith", "joy", "chase", "drew", "pat", "rob", "sue", "dash", "page", "miles", "guy", "jack", "ray", "max", "hey", "hi", "hello", "dear", "contact", "owner", "from", "to", "cc", "assigned", "reviewed", "welcome", "meeting", "call", "ask", "thanks", "user", "customer", "account", "manager", "mr", "mrs", "ms", "dr"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String: [Range<Int>]] = [:]

    static func find(in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        for m in run.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            let s = String(text[r])
            for o in names(s) { out.append(text.index(r.lowerBound, offsetBy: o.lowerBound)..<text.index(r.lowerBound, offsetBy: o.upperBound)) }
        }
        // Scripts without capitals: the model gets the text as it is.
        if text.unicodeScalars.contains(where: { $0.value >= 0x0590 && $0.properties.isAlphabetic }) { out += tagged(text, in: text.startIndex..<text.endIndex) }
        return out
    }

    /// Character offsets of the names inside a run of capitalised words.
    private static func names(_ s: String) -> [Range<Int>] {
        guard s.count > 2 else { return [] }
        lock.lock(); let known = seen[s]; lock.unlock()
        if let known { return known }
        let out = look(s)
        lock.lock(); if seen.count > 20_000 { seen = [:] }; seen[s] = out; lock.unlock()
        return out
    }
    private static func look(_ s: String) -> [Range<Int>] {
        var words = s.split(separator: " ").map(String.init), skipped = 0
        // "Contact Fatima", "Dear Jorge": the first word belongs to the sentence.
        while words.count > 1, common.contains(words[0].lowercased()), words.count > 2 || !["will", "mark", "grace", "rose", "bill", "frank", "jack", "ray", "max", "may", "grant", "hope", "faith", "joy", "drew", "pat", "rob", "sue", "guy", "miles", "chase"].contains(words[0].lowercased()) { skipped += words[0].count + 1; words.removeFirst() }
        if words.allSatisfy({ common.contains($0.lowercased()) }) { return [] }   // "Will Grant access…"
        // SHOUTED names read like acronyms to the model.
        let w = words.map { $0.count > 2 && $0 == $0.uppercased() ? $0.capitalized : $0 }.joined(separator: " ")
        let hits = frames.map { f -> [Range<Int>] in
            let t = f.0 + w + f.1, a = t.index(t.startIndex, offsetBy: f.0.count), b = t.index(a, offsetBy: w.count)
            return tagged(t, in: a..<b).map { t.distance(from: a, to: $0.lowerBound)..<t.distance(from: a, to: $0.upperBound) }
        }
        // Two words are strong evidence already; a single one must convince both sentences.
        let found = words.count > 1 ? (hits[0].isEmpty ? hits[1] : hits[0]) : hits.contains(where: \.isEmpty) ? [] : hits[0]
        return found.map { ($0.lowerBound + skipped)..<($0.upperBound + skipped) }
    }
    private static func tagged(_ t: String, in r: Range<String.Index>) -> [Range<String.Index>] {
        let g = NLTagger(tagSchemes: [.nameType])
        g.string = t
        var out: [Range<String.Index>] = []
        g.enumerateTags(in: t.startIndex..<t.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, x in
            if tag == .personalName, x.overlaps(r) { out.append(x.clamped(to: r)) }
            return true
        }
        return out
    }
}
