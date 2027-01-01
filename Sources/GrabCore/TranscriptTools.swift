import Foundation

public enum TranscriptTools {
    static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "er", "erm", "hmm", "mmm", "eh", "ehm"]

    static func bare(_ s: String) -> String {
        s.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    public static func fillerWords(in words: [Word]) -> Set<Int> {
        Set(words.filter { fillers.contains(bare($0.text)) }.map(\.id))
    }

    /// Consecutive deleted words become one cut, stretched into the pauses beside
    /// them but never into a neighbouring word that is staying.
    public static func cuts(for deleted: Set<Int>, in words: [Word], duration: Double) -> [Span] {
        var out: [Span] = []
        var i = 0
        while i < words.count {
            guard deleted.contains(words[i].id) else { i += 1; continue }
            var j = i
            while j + 1 < words.count, deleted.contains(words[j + 1].id) { j += 1 }
            let before = i > 0 ? words[i - 1].end : 0
            let after = j + 1 < words.count ? words[j + 1].start : duration
            out.append(Span(max(before, words[i].start - 0.05), min(max(after, words[j].end), words[j].end + 0.05)))
            i = j + 1
        }
        return out
    }

    /// Pauses longer than `minimum`, keeping a little air on both sides.
    public static func silences(words: [Word], duration: Double, minimum: Double = 1.0, padding: Double = 0.2) -> [Span] {
        guard !words.isEmpty else { return [] }
        var out: [Span] = []
        var last = 0.0
        for w in words + [Word(id: -1, text: "", start: duration, end: duration)] {
            if w.start - last >= minimum { out.append(Span(last + (last == 0 ? 0 : padding), w.start - (w.id == -1 ? 0 : padding))) }
            last = max(last, w.end)
        }
        return out
    }

    public struct Caption: Equatable, Sendable { public var text: String; public var span: Span }

    public static func captions(words: [Word], deleted: Set<Int> = [], maxCharacters: Int = 42) -> [Caption] {
        var out: [Caption] = []
        var broke = true
        for w in words where !deleted.contains(w.id) {
            let t = w.text.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if !broke, var c = out.last, c.text.count + t.count + 1 <= maxCharacters, w.start - c.span.end < 0.8 {
                c.text += " " + t; c.span.end = w.end
                out[out.count - 1] = c
            } else {
                out.append(Caption(text: t, span: Span(w.start, w.end)))
            }
            broke = t.hasSuffix(".") || t.hasSuffix("?") || t.hasSuffix("!")
        }
        // Linger briefly, without running into the next caption.
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].span.start : .infinity
            out[i].span.end = min(out[i].span.end + 0.6, next)
        }
        return out
    }
}
