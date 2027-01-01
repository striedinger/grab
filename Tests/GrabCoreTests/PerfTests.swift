import AppKit
import AVFoundation
import XCTest
@testable import GrabCore

final class PerfTests: XCTestCase {
    func testTextRecognitionSpeed() async throws {
        let img = MediaTests.page((0..<12).map { "Line \($0) of ordinary interface text" })
        for i in 0..<3 {
            let t = Date(); _ = try await TextScanner.scan(img)
            print("PERF ocr run \(i): \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        }
    }
    /// What each step of a slider costs on a recording with a lot of blur in it.
    @MainActor func testEditingAHeavilyBlurredRecording() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at: d) }
        let l = try Library(folder: d.appendingPathComponent("f"), support: d.appendingPathComponent("s"))
        var r = Recording(duration: 600, hasMic: false, hasSystemAudio: false); r.isPrivate = true
        r.masks = (0..<54_000).map { i in let t = Double(i / 90); return .init(rect: CGRect(x: Double(i % 9) / 10, y: Double(i % 90) / 100, width: 0.05, height: 0.008), start: t, end: t + 1) }
        func ms(_ n: Int = 1, _ f: () throws -> Void) rethrows -> String { let t = CACurrentMediaTime(); for _ in 0..<n { try f() }; return String(format: "%.2f ms", (CACurrentMediaTime() - t) * 1000 / Double(n)) }
        print("PERF heavy blur: saving at once \(try ms(5) { try l.save(r) }), saving soon \(ms(60) { l.saveSoon(r) { _ in } })")
        l.flush()
        let all = r.masks!, x = MaskIndex.of(all); var t = 0.0, n = 0
        print("PERF heavy blur: finding a frame's areas one by one \(ms(100) { t += 0.3; n += all.filter { t >= $0.start && t < $0.end }.count }), by time \(ms(1000) { t += 0.03; n += x.at(t).count }), same list again \(ms(100) { _ = MaskIndex.of(all) })")
        XCTAssertGreaterThan(n, 0)
    }
    func testLongPageCheckedForPrivateInfo() async throws {
        let w = 1520, h = 7600, c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        for i in 0..<108 { ("Row \(i) belongs to account 8821\(1000 + i) and is paid" as NSString).draw(at: CGPoint(x: 60, y: 30 + i * 70), withAttributes: [.font: NSFont.systemFont(ofSize: 32)]) }
        NSGraphicsContext.restoreGraphicsState()
        let i = c.makeImage()!; _ = try Privacy.read(i)
        let t = Date(), r = try Privacy.read(i); print("PERF long page, 5 screens: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        XCTAssertGreaterThanOrEqual(r.hits.count, 108); let rows = r.lines.compactMap { $0.split(separator: " ").dropFirst().first.flatMap { Int($0) } }
        XCTAssertEqual(rows, rows.sorted()); XCTAssertTrue(Set(rows).isSuperset(of: 1..<108)); XCTAssertLessThan(rows.count, 114, "overlaps are read once")
    }
    func testLongRecordingWithKeys() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.mp4"), o = d.appendingPathComponent("o.mp4")
        var r = try await Fake.movie(u, seconds: 40, size: (3024, 1964), mic: true, system: false)
        r.keys = [KeyPress("⌘K", at: 5), KeyPress("⌘Z", at: 22)]
        var t = Date(); try await Exporter.export(master: u, recording: r, to: o, h264: false)
        let fast = Date().timeIntervalSince(t)
        t = Date(); try await Exporter.transcode(master: u, recording: r, to: d.appendingPathComponent("b.mp4"), h264: false, fps: 30, mark: nil, stamp: nil) { _ in }
        print("PERF 40 s retina, 2 shortcuts: \(Int(fast * 1000)) ms, making all of it \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        XCTAssertLessThan(fast, Date().timeIntervalSince(t))
    }
    func testRetinaExportSpeedAndSize() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.mp4"), o = d.appendingPathComponent("o.mp4")
        var r = try await Fake.movie(u, seconds: 10, size: (3024, 1964), mic: true, system: false)
        func size(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size]) as? Int ?? 0) / 1024 }
        var t = Date(); try await Exporter.export(master: u, recording: r, to: o, h264: false)
        print("PERF 10 s retina, nothing to render: \(Int(Date().timeIntervalSince(t) * 1000)) ms, \(size(o)) KB")
        r.strokes = [Stroke(kind: .freehand, points: (0..<60).map { CGPoint(x: 0.1 + Double($0) / 80, y: 0.3 + 0.1 * sin(Double($0) / 5)) }, times: (0..<60).map { 2 + Double($0) / 60 })]
        var c = r; c.strokes = []; c.clicks = [1.0, 3, 5, 7, 9].map { Click(point: CGPoint(x: 0.4, y: 0.4), time: $0) }
        t = Date(); try await Exporter.export(master: u, recording: c, to: o, h264: false)
        print("PERF 10 s retina with 5 clicks: \(Int(Date().timeIntervalSince(t) * 1000)) ms, \(size(o)) KB")
        c.clicks = []; c.hasWatermark = true
        t = Date(); try await Exporter.export(master: u, recording: c, to: o, h264: false, mark: Watermark(text: "Mark", logo: nil, place: .everywhere))
        print("PERF 10 s retina with watermark: \(Int(Date().timeIntervalSince(t) * 1000)) ms, \(size(o)) KB")
        t = Date(); try await Exporter.export(master: u, recording: r, to: o, h264: false)
        let s = Date().timeIntervalSince(t)
        print("PERF 10 s retina with highlight: \(Int(s * 1000)) ms, \(size(o)) KB")
        XCTAssertLessThan(s, 10, "slower than real time")
    }
}
