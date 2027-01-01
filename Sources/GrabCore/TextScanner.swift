import CoreGraphics
import Vision

public enum TextScanner {
    public struct Line: Sendable {
        public var text: String
        /// Pixel rect, top-left origin.
        public var rect: CGRect
        public var sensitive: [CGRect]
    }

    public static func scan(_ image: CGImage) async throws -> [Line] {
        var out: [Line] = []
        for r in Privacy.parts(image.width, image.height) {
            guard let i = r.count == image.height ? image : image.cropping(to: CGRect(x: 0, y: r.lowerBound, width: image.width, height: r.count)) else { continue }
            let dy = CGFloat(r.lowerBound), before = out
            for l in try await part(i) {
                // Cut through by the edge; the next part has it whole.
                if l.rect.minY < 3 && r.lowerBound > 0 || l.rect.maxY > CGFloat(r.count) - 3 && r.upperBound < image.height { continue }
                let n = Line(text: l.text, rect: l.rect.offsetBy(dx: 0, dy: dy), sensitive: l.sensitive.map { $0.offsetBy(dx: 0, dy: dy) })
                // Parts overlap, so a line can be seen twice.
                if !before.contains(where: { abs($0.rect.midY - n.rect.midY) < n.rect.height / 2 && $0.rect.intersects(n.rect) }) { out.append(n) }
            }
        }
        return out
    }
    private static func part(_ image: CGImage) async throws -> [Line] {
        try await Task.detached(priority: .utility) {
            let done = try Recognizer.perform({
                let r = VNRecognizeTextRequest()
                r.recognitionLevel = .accurate
                // Language correction "fixes" keys, emails and code into words.
                r.usesLanguageCorrection = false
                // No language detection: it can make macOS load further models for a minute,
                // and everything else that reads text queues up behind that.
                return [r]
            }, on: image)
            guard let req = done[0] as? VNRecognizeTextRequest else { return [] }
            let w = CGFloat(image.width), h = CGFloat(image.height)
            func px(_ b: CGRect) -> CGRect { CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h) }
            return (req.results ?? []).compactMap { o -> Line? in
                guard let c = o.topCandidates(1).first else { return nil }
                let s = c.string
                let hits = Sensitive.find(in: s).map { m -> CGRect in
                    let b = (try? c.boundingBox(for: m.range))?.boundingBox ?? o.boundingBox
                    return px(b).insetBy(dx: -4, dy: -3)
                }
                return Line(text: s, rect: px(o.boundingBox), sensitive: hits)
            }
        }.value
    }
}
