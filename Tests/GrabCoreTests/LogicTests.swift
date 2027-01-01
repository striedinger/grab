import XCTest
@testable import GrabCore

final class LogicTests: XCTestCase {
    func words(_ a: [(String, Double, Double)]) -> [Word] { a.enumerated().map { Word(id: $0, text: $1.0, start: $1.1, end: $1.2) } }

    func testFlipIsItsOwnInverseAcrossDisplays() {
        for r in [CGRect(x: 10, y: 20, width: 300, height: 200), CGRect(x: -1920, y: -300, width: 50, height: 60), CGRect(x: 1512, y: 1200, width: 9, height: 9)] {
            XCTAssertEqual(Geometry.flip(Geometry.flip(r, primaryHeight: 982), primaryHeight: 982), r)
        }
        XCTAssertEqual(Geometry.flip(CGRect(x: 0, y: 0, width: 100, height: 100), primaryHeight: 982).minY, 882)
    }
    func testPixelSizeIsEvenAndCapped() {
        let a = Geometry.pixelSize(points: CGSize(width: 333.5, height: 101), scale: 2)
        XCTAssertEqual(a.0 % 2, 0); XCTAssertEqual(a.1 % 2, 0)
        let b = Geometry.pixelSize(points: CGSize(width: 3000, height: 1500), scale: 2)
        XCTAssertEqual(b.0, 4096); XCTAssertEqual(b.1, 2048)
    }
    func testTimeMapHandlesOverlapsAndEdges() {
        let m = TimeMap(trim: Span(1, 10), cuts: [Span(4, 6), Span(2, 3), Span(5, 7), Span(0, 1.5), Span(9.5, 20)])
        XCTAssertEqual(m.kept, [Span(1.5, 2), Span(3, 4), Span(7, 9.5)])
        XCTAssertEqual(m.outputDuration, 4, accuracy: 1e-9)
        XCTAssertEqual(m.source(at: 0.75), 3.25, accuracy: 1e-9)
        XCTAssertNil(m.output(at: 5))
        for t in stride(from: 0.0, to: 4, by: 0.13) { XCTAssertEqual(m.output(at: m.source(at: t))!, t, accuracy: 1e-9) }
    }
    func testCuttingEverythingLeavesNothing() {
        XCTAssertTrue(TimeMap(trim: Span(0, 5), cuts: [Span(0, 5)]).kept.isEmpty)
    }
    func testDeletedWordsNeverEatNeighbours() {
        let w = words([("So", 0.5, 0.7), ("um", 0.72, 0.9), ("uh", 0.95, 1.1), ("hello", 1.12, 1.5)])
        let c = TranscriptTools.cuts(for: [1, 2], in: w, duration: 2)
        XCTAssertEqual(c.count, 1)
        XCTAssertGreaterThanOrEqual(c[0].start, 0.7); XCTAssertLessThanOrEqual(c[0].end, 1.12)
        XCTAssertEqual(TranscriptTools.fillerWords(in: words([("Um,", 0, 1), ("umbrella", 1, 2), ("Er...", 2, 3)])), [0, 2])
    }
    func testSilences() {
        let w = words([("a", 2, 2.5), ("b", 2.7, 3), ("c", 6, 6.5)])
        XCTAssertEqual(TranscriptTools.silences(words: w, duration: 9), [Span(0, 1.8), Span(3.2, 5.8), Span(6.7, 9)])
        XCTAssertEqual(TranscriptTools.silences(words: [], duration: 9), [])
    }
    func testCaptionsBreakAndNeverOverlap() {
        let w = words([("Open", 0, 0.3), ("this.", 0.3, 0.6), ("Then", 0.7, 0.9), ("click", 1, 1.2), ("save", 5, 5.4)])
        let c = TranscriptTools.captions(words: w)
        XCTAssertEqual(c.map(\.text), ["Open this.", "Then click", "save"])
        for (a, b) in zip(c, c.dropFirst()) { XCTAssertLessThanOrEqual(a.span.end, b.span.start) }
        XCTAssertEqual(TranscriptTools.captions(words: w, deleted: [3]).map(\.text), ["Open this.", "Then", "save"])
    }
    func testPlacedZooms() {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1), a = FocusZoom(start: 1, end: 4, point: CGPoint(x: 0.9, y: 0.1), scale: 2), b = FocusZoom(start: 4.2, end: 8, point: CGPoint(x: 0.3, y: 0.6), scale: 3)
        let z = ZoomPlan(clicks: [Click(point: CGPoint(x: 0.5, y: 0.5), time: 2)], zooms: [b, a])
        XCTAssertEqual(z.shots.count, 2, "a placed zoom wins over a click")
        XCTAssertEqual(z.viewport(at: 0.99), full); XCTAssertEqual(z.viewport(at: 8.01), full)
        XCTAssertEqual(z.viewport(at: 2.5).minX, a.frame.minX, accuracy: 1e-9); XCTAssertEqual(z.viewport(at: 2.5).width, 0.5, accuracy: 1e-9)
        XCTAssertEqual(z.viewport(at: 6).width, 1.0 / 3, accuracy: 1e-9)
        var last = z.viewport(at: 0)
        for t in stride(from: 0.0, to: 9, by: 1.0 / 60) {
            let v = z.viewport(at: t); defer { last = v }
            XCTAssertTrue(v.minX >= -1e-9 && v.minY >= -1e-9 && v.maxX <= 1 + 1e-9 && v.maxY <= 1 + 1e-9)
            XCTAssertLessThan(abs(v.midX - last.midX) + abs(v.midY - last.midY) + abs(v.width - last.width), 0.08, "jump at \(t)")
            if t > 3.6, t < 4.6 { XCTAssertLessThan(v.width, 0.51, "goes straight across") }
        }
        var f = a; f.frame = CGRect(x: 0.2, y: 0.3, width: 0.25, height: 0.25); XCTAssertEqual(f.scale, 4); XCTAssertEqual(f.frame.minX, 0.2, accuracy: 1e-9)
        // Made from clicks, they look the same as following the clicks.
        let c = [Click(point: CGPoint(x: 0.1, y: 0.2), time: 2), Click(point: CGPoint(x: 0.8, y: 0.7), time: 3.2), Click(point: CGPoint(x: 0.5, y: 0.5), time: 12)]
        let one = ZoomPlan(clicks: c), two = ZoomPlan(clicks: [], zooms: FocusZoom.following(c, duration: 20))
        for t in stride(from: 0.0, to: 16, by: 0.1) { XCTAssertEqual(one.viewport(at: t).midX, two.viewport(at: t).midX, accuracy: 1e-6); XCTAssertEqual(one.viewport(at: t).width, two.viewport(at: t).width, accuracy: 1e-6) }
    }
    func testZoomStaysInFrameAndMovesSmoothly() {
        let z = ZoomPlan(clicks: [Click(point: CGPoint(x: 0.02, y: 0.99), time: 2), Click(point: CGPoint(x: 0.9, y: 0.1), time: 3.5), Click(point: CGPoint(x: 0.5, y: 0.5), time: 12)])
        XCTAssertEqual(z.shots.count, 2)
        XCTAssertEqual(z.viewport(at: 0).width, 1); XCTAssertEqual(z.viewport(at: 9).width, 1)
        XCTAssertEqual(z.viewport(at: 2.2).width, 1 / 1.8, accuracy: 1e-6)
        // Fastest this pan can legitimately go: smoothstep peaks at 1.5x its average speed.
        let limit = 1.5 * (0.88 + 0.89) / ZoomPlan.ease / 60 * 1.05
        var last = z.viewport(at: 0)
        for t in stride(from: 0.0, to: 16, by: 1.0 / 60) {
            let v = z.viewport(at: t)
            XCTAssertTrue(v.minX >= -1e-9 && v.minY >= -1e-9 && v.maxX <= 1 + 1e-9 && v.maxY <= 1 + 1e-9)
            XCTAssertLessThan(abs(v.midX - last.midX) + abs(v.midY - last.midY) + abs(v.width - last.width), limit, "jump at \(t)")
            last = v
        }
    }
    func testStrokeFades() {
        let s = Stroke(kind: .freehand, points: [.zero, .zero], times: [1, 2])
        XCTAssertEqual(s.opacity(at: 0.9), 0); XCTAssertEqual(s.opacity(at: 3), 1)
        XCTAssertEqual(s.opacity(at: 4.2), 0.5, accuracy: 0.01); XCTAssertEqual(s.opacity(at: 4.5), 0)
    }
    func testSensitive() {
        func k(_ s: String) -> [String] { Sensitive.find(in: s).map { String(s[$0.range]) } }
        XCTAssertEqual(k("mail ana.b@example.co.uk now"), ["ana.b@example.co.uk"])
        XCTAssertEqual(k("card 4242 4242 4242 4242 ok"), ["4242 4242 4242 4242"])
        XCTAssertEqual(k("order 4242 4242 4242 4243"), [])
        XCTAssertEqual(k("ghp_abcdefghijklmnopqrstuvwxyz0123456789").count, 1)
        XCTAssertEqual(k("API_KEY=abc123xyz789").count, 1)
        XCTAssertEqual(k("The quick brown fox, 2026-12-27 10:00, v1.2.3 @mention"), [])
    }
    func testNamesAreSafeForFiles() {
        XCTAssertEqual(Naming.clean("../../etc/passwd: \"hi\"\n"), "etc passwd hi")
        XCTAssertLessThanOrEqual(Naming.clean(String(repeating: "word ", count: 50)).count, 60)
        XCTAssertEqual(Naming.parse("**Title:** Login Error Page\nSummary: A page."), Naming.Name(title: "Login Error Page", summary: "A page."))
        XCTAssertNil(Naming.parse("I can't help with that"))
    }
    func testLibraryRenameSearchAndCollision() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: d) }
        let l = try Library(folder: d.appendingPathComponent("f"), support: d.appendingPathComponent("s"))
        for n in ["a", "b"] {
            var c = Capture(kind: .image, fileName: "\(n).png"); c.text = n == "a" ? "Invoice Bogotá" : "other"
            try Data([1]).write(to: l.url(c)); l.add(c)
        }
        l.rename(l.items[0].id, to: "Same"); l.rename(l.items[1].id, to: "Same")
        XCTAssertEqual(Set(l.items.map(\.fileName)), ["Same.png", "Same 2.png"])
        XCTAssertTrue(l.items.allSatisfy { FileManager.default.fileExists(atPath: l.url($0).path) })
        XCTAssertEqual(l.search("bogota invoice").count, 1)
        l.flush()
        XCTAssertEqual(try Library(folder: l.folder, support: l.support).items, l.items)
    }

    func testMarksLastUntilPutDownAndSurviveSaving() throws {
        var s = Stroke(kind: .text, points: [.zero, .zero], times: [101, 102], text: "Look"); s.until = 108
        let r = s.since(100)
        XCTAssertEqual(r.times, [1, 2]); XCTAssertEqual(r.until, 8); XCTAssertEqual(r.opacity(at: 7.9), 1); XCTAssertEqual(r.opacity(at: 8.5), 0)
        XCTAssertEqual(r.moved(by: 2).end, r.end + 2, accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode(Stroke.self, from: JSONEncoder().encode(r)), r)
        // Recordings made before these tools existed still open.
        let old = #"{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","kind":"box","points":[[0,0],[1,1]],"times":[0,1]}"#
        XCTAssertNil(try JSONDecoder().decode(Stroke.self, from: Data(old.utf8)).until)
    }
    /// Every tool leaves something where it was drawn, and nothing outside the area it repaints.
    func testEveryToolDrawsInsideItsArea() throws {
        let size = CGSize(width: 800, height: 500)
        for k in [Stroke.Kind.arrow, .box, .spotlight, .text, .freehand, .pulse] {
            let s = Stroke(kind: k, points: [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.6, y: 0.6)], times: [0, 0.2], text: k == .text ? "Look at this" : nil)
            let area = OverlayRenderer.dirtyRect(strokes: [s], clicks: [], at: 1, size: size)
            let c = CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 3200, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.translateBy(x: 0, y: 500); c.scaleBy(x: 1, y: -1)
            OverlayRenderer.draw(strokes: [s], clicks: [], at: 1, in: c, size: size)
            let px = c.data!.assumingMemoryBound(to: UInt8.self)
            var inside = 0, outside = 0
            for y in 0..<500 { for x in 0..<800 where px[y * 3200 + x * 4 + 3] > 8 { if area.contains(CGPoint(x: x, y: y)) { inside += 1 } else { outside += 1 } } }
            XCTAssertGreaterThan(inside, 200, k.rawValue); XCTAssertEqual(outside, 0, k.rawValue)
            if k == .spotlight { XCTAssertEqual(px[225 * 3200 + 360 * 4 + 3], 0, "the lit part must stay clear") }
        }
    }
    func testWatermarkGoesWhereItWasPut() throws {
        func ink(_ p: Watermark.Place) throws -> [Bool] {
            let w = try XCTUnwrap(Watermark(text: "Acme", logo: nil, place: p))
            let c = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 3600, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.translateBy(x: 0, y: 600); c.scaleBy(x: 1, y: -1); w.draw(in: c, size: CGSize(width: 900, height: 600))
            let px = c.data!.assumingMemoryBound(to: UInt8.self)
            return (0..<9).map { n in (0..<200).contains { y in (0..<300).contains { x in px[(n / 3 * 200 + y) * 3600 + (n % 3 * 300 + x) * 4 + 3] > 20 } } }
        }
        for (p, cell) in [(Watermark.Place.topLeft, 0), (.topRight, 2), (.center, 4), (.bottomLeft, 6), (.bottomRight, 8)] { XCTAssertEqual(try ink(p), (0..<9).map { $0 == cell }, p.rawValue) }
        XCTAssertEqual(try ink(.everywhere), Array(repeating: true, count: 9))
    }
    /// Whatever part is cropped to, the watermark is in it.
    func testWatermarkLeavesNothingCleanToCropTo() throws {
        for (W, H, text) in [(1200, 800, "Acme"), (3024, 1964, "Jamie Rivera"), (1000, 300, "Confidential")] {
            let w = try XCTUnwrap(Watermark(text: text, logo: nil))
            XCTAssertEqual(w.place, .everywhere)
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: 1, y: -1); w.draw(in: c, size: CGSize(width: W, height: H))
            let px = c.data!.assumingMemoryBound(to: UInt8.self), n = max(60, min(W, H) / 6)
            for y in stride(from: 0, through: H - n, by: n / 2) { for x in stride(from: 0, through: W - n, by: n / 2) {
                let inked = (y..<y + n).contains { r in (x..<x + n).contains { px[(r * W + $0) * 4 + 3] > 20 } }
                XCTAssertTrue(inked, "\(W)x\(H): clean \(n) px square at \(x),\(y)")
            } }
        }
    }
}
