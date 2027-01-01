import QuartzCore
import XCTest
@testable import GrabCore
/// A library that has been in use for years must still feel instant.
final class ScaleTests: XCTestCase {
    static func big(_ n: Int) throws -> (Library, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scale-\(UUID().uuidString)")
        let words = "invoice billing customer report chart meeting payment settings account profile calendar weather recipe travel flight hotel budget design review release server error deploy terminal editor window browser search music photo".split(separator: " ").map(String.init)
        var seed = 7; func next() -> String { seed = (seed &* 1103515245 &+ 12345) & 0x7fffffff; return words[(seed >> 8) % words.count] }
        let all = (0..<n).map { i -> Capture in
            var c = Capture(kind: i % 4 == 0 ? .video : .image, fileName: "\(next()) \(next()) \(i).png"); c.summary = "\(next()) \(next()) \(next())"
            c.text = (0..<220).map { _ in next() }.joined(separator: " "); c.labels = (0..<6).map { _ in next() }; return c
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: dir.appendingPathComponent("index.json"))
        return (try Library(folder: dir.appendingPathComponent("files"), support: dir), dir)
    }
    func ms(_ f: () -> Void) -> Double { let t = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - t) * 1000 }
    func testSearchingALargeLibrary() throws {
        var l: Library!, dir: URL!
        print("PERF open 2000 captures: \(ms { (l, dir) = try! Self.big(2000) }) ms with making them, \(ms { _ = try? Library(folder: dir.appendingPathComponent("files"), support: dir) }) ms opening")
        defer { try? FileManager.default.removeItem(at: dir) }
        for q in ["inv", "invoice page", "zzz"] { var n = 0, r = 0; let a = ms { n = l.search(q).count }, b = ms { r = l.related(q).count }, c = ms { r = l.related(q).count }; print("PERF search “\(q)” \(Int(a)) ms (\(n)), related \(Int(b)) then \(Int(c)) ms (\(r))")
            XCTAssertLessThan(c, 60, "typing would stutter") }
    }
    /// The quick way finds what the plain way does.
    func testSameAnswers() throws {
        let (l, dir) = try Self.big(300)
        defer { try? FileManager.default.removeItem(at: dir) }
        l.update(l.items[3].id) { $0.text = "Café Zürich RÉSUMÉ naïve 東京 50% off"; $0.labels = ["coffee shop"] }
        for q in ["inv", "cafe", "CAFÉ zurich", "resume", "東京", "50%", "invoice page", "  ", "nowhere", "billing 12", "holiday"] {
            let terms = q.split(whereSeparator: \.isWhitespace).map(String.init)
            let want = l.items.filter { c in let hay = [c.fileName, c.summary, c.text, c.app ?? ""].joined(separator: "\n"); return terms.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
            XCTAssertEqual(l.search(q).map(\.id), want.map(\.id), q)
            let fits = l.items.filter { c in !want.contains { $0.id == c.id } }.map { Meaning.fit(q, ($0.labels ?? []) + ($0.summary.isEmpty ? [] : [$0.summary, ($0.fileName as NSString).deletingPathExtension])) }, best = fits.max() ?? 0
            XCTAssertEqual(l.related(q).count, q.count > 2 ? min(12, fits.filter { $0 >= max(Meaning.enough, best * 0.75) }.count) : 0, q)
        }
        // A change is found right away.
        l.update(l.items[5].id) { $0.text = "xylophone" }; XCTAssertEqual(l.search("xylo").count, 1)
    }
    func testWarmUp() { print("PERF encoder \(Int(ms { VideoSettings.warmUp() })) ms"); print("PERF recognizer \(Int(ms { Recognizer.prepare() })) ms") }
}
