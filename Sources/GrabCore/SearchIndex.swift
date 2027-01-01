import Foundation

/// Search that keeps up with typing, however many captures there are. Each capture's words
/// are folded (no capitals, no accents) once and kept until the capture changes.
final class SearchIndex: @unchecked Sendable {
    private struct Entry { let of: Capture, hay: [UInt8], labels: [String] }
    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    private static func fold(_ s: String) -> [UInt8] { Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8) }
    private func entry(_ c: Capture) -> Entry {
        // Unchanged text shares its storage, so this comparison is quick.
        if let e = entries[c.id], e.of == c { return e }
        let labels = (c.labels ?? []) + (c.summary.isEmpty ? [] : [c.summary, (c.fileName as NSString).deletingPathExtension])
        let e = Entry(of: c, hay: Self.fold([c.fileName, c.summary, c.text, c.app ?? ""].joined(separator: "\n")), labels: Array(Set(labels.flatMap(Meaning.words))))
        entries[c.id] = e
        return e
    }
    func clear() { lock.withLock { entries = [:] } }

    /// Every word has to be in it somewhere.
    func search(_ q: String, in items: [Capture]) -> [Capture] {
        let terms = q.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }.filter { !$0.isEmpty }
        return lock.withLock { items.filter { c in let h = entry(c).hay; return terms.allSatisfy { Self.contains(h, $0) } } }
    }
    private static func contains(_ h: [UInt8], _ n: [UInt8]) -> Bool {
        h.withUnsafeBytes { a in n.withUnsafeBytes { b in a.count >= b.count && memmem(a.baseAddress!, a.count, b.baseAddress!, b.count) != nil } }
    }
    /// The ones that fit what was meant although the words aren't in them, best first.
    func related(_ q: String, in items: [Capture], without found: [Capture]) -> [Capture] {
        let asked = Meaning.words(q)
        guard q.count > 2, !asked.isEmpty else { return [] }
        let skip = Set(found.map(\.id))
        return lock.withLock {
            // Captures share most of their words, so each pair is compared once.
            var known = Array(repeating: [String: Double](), count: asked.count)
            func fit(_ labels: [String]) -> Double {
                var sum = 0.0
                for (i, a) in asked.enumerated() {
                    var best = 0.0
                    for l in labels {
                        let d: Double
                        if let k = known[i][l] { d = k } else { d = Meaning.likeness(a, l); known[i][l] = d }
                        if d > best { best = d }
                    }
                    sum += best
                }
                return sum / Double(asked.count)
            }
            let all = items.filter { !skip.contains($0.id) }.map { ($0, fit(entry($0).labels)) }
            let best = all.map(\.1).max() ?? 0
            return Array(all.filter { $0.1 >= max(Meaning.enough, best * 0.75) }.sorted { $0.1 > $1.1 }.prefix(12).map(\.0))
        }
    }
}
