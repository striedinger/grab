import Foundation

/// Finds things people usually don't mean to share.
public enum Sensitive {
    public enum Kind: String, Sendable { case email, key, card, secret }
    public struct Match: Equatable, Sendable { public var kind: Kind; public var range: Range<String.Index> }

    static let patterns: [(Kind, NSRegularExpression)] = ([
        (.email, #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#),
        (.key, #"\b(?:sk|pk|rk)[-_][A-Za-z0-9_\-]{16,}"#),
        (.key, #"\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}"#),
        (.key, #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#),
        (.key, #"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#),
        (.key, #"\bAIza[A-Za-z0-9_\-]{30,}"#),
        (.key, #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.?[A-Za-z0-9_\-]*"#),
        (.key, #"(?i)(?<=bearer )[A-Za-z0-9._\-]{16,}"#),
        (.secret, #"(?i)(?:password|passwd|secret|token|api[_-]?key)["']?\s*[:=]\s*["']?[^\s"']{6,}"#),
        (.card, #"\b\d(?:[ \-]?\d){12,18}\b"#),
    ] as [(Kind, String)]).map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    static func luhn(_ s: Substring) -> Bool {
        let d = s.compactMap(\.wholeNumberValue)
        guard (13...19).contains(d.count) else { return false }
        var sum = 0
        for (i, n) in d.reversed().enumerated() {
            let v = i % 2 == 1 ? n * 2 : n
            sum += v > 9 ? v - 9 : v
        }
        return sum % 10 == 0
    }

    public static func find(in text: String) -> [Match] {
        var out: [Match] = []
        let all = NSRange(text.startIndex..., in: text)
        for (kind, re) in patterns {
            for m in re.matches(in: text, range: all) {
                guard let r = Range(m.range, in: text) else { continue }
                if kind == .card, !luhn(text[r]) { continue }
                if out.contains(where: { $0.range.overlaps(r) }) { continue }
                out.append(Match(kind: kind, range: r))
            }
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
