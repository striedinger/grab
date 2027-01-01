import AVFoundation
import XCTest
@testable import GrabCore

/// Copying untouched stretches must give the same video as making all of it.
final class SpliceTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent("splice-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Brightness in the middle and near a corner, at each tick.
    func shades(_ u: URL) async throws -> (shades: [Double: (Int, Int)], tracks: Int, formats: Int, video: Double, audio: Double?) {
        let a = AVURLAsset(url: u), t = try await a.loadTracks(withMediaType: .video)[0], r = try AVAssetReader(asset: a)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]); r.add(o); r.startReading()
        var out: [Double: (Int, Int)] = [:]
        while let s = o.copyNextSampleBuffer() { guard let b = s.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b), w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
            out[(s.presentationTimeStamp.seconds * 30).rounded()] = (Int(p[h / 2 * row + w / 2 * 4 + 1]), Int(p[h / 8 * row + w / 8 * 4 + 1])) }
        XCTAssertEqual(r.status, .completed)
        let sound = try await a.loadTracks(withMediaType: .audio).first
        return (out, try await a.load(.tracks).count, try await t.load(.formatDescriptions).count, try await t.load(.timeRange).end.seconds, try await sound?.load(.timeRange).end.seconds)
    }
    func compare(_ name: String, seconds: Double = 20, h264: Bool = false, still: Double = .infinity, expectSplice: Bool = true, _ edit: (inout Recording) -> Void) async throws {
        let m = dir.appendingPathComponent("\(name).mp4"), a = dir.appendingPathComponent("\(name)-a.mp4"), b = dir.appendingPathComponent("\(name)-b.mp4"), work = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var r = try await Fake.movie(m, seconds: seconds, mic: true, system: true, h264: h264, stillAfter: still); edit(&r)
        var t = Date(); let did = try await Splicer.splice(master: m, recording: r, to: a, work: work, h264: h264, fps: 30, mark: nil, stamp: nil) { _ in }; let fast = Date().timeIntervalSince(t)
        XCTAssertEqual(did, expectSplice, name); guard did else { return }
        t = Date(); try await Exporter.transcode(master: m, recording: r, to: b, h264: h264, fps: 30, mark: nil, stamp: nil) { _ in }
        print("BENCH splice \(name): \(Int(fast * 1000)) ms, all of it \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        let x = try await shades(a), y = try await shades(b)
        XCTAssertEqual(x.formats, 1); XCTAssertEqual(x.tracks, y.tracks)
        XCTAssertEqual(x.video, y.video, accuracy: 0.04); XCTAssertEqual(x.audio!, y.audio!, accuracy: 0.05)
        // What is on screen at each tick: the newest frame so far.
        var worst = 0, p = x.shades[0]!, q = y.shades[0]!, bad = 0
        for k in 0..<Int(y.video * 30) { p = x.shades[Double(k)] ?? p; q = y.shades[Double(k)] ?? q; let d = max(abs(p.0 - q.0), abs(p.1 - q.1)); worst = max(worst, d); if d > 4 { bad += 1 } }
        XCTAssertEqual(bad, 0, "\(name): \(bad) moments differ, by up to \(worst)")
    }
    static let line = Stroke(kind: .freehand, points: (0..<60).map { CGPoint(x: 0.1 + Double($0) / 80, y: 0.5) }, times: (0..<60).map { 6 + Double($0) / 60 })
    func testDrawingAndKeys() async throws { try await compare("draw") { $0.strokes = [Self.line]; $0.keys = [KeyPress("⌘K", at: 13)] } }
    func testCutsAndTrim() async throws { try await compare("cut") { $0.trim = Span(1.3, 19.1); $0.cuts = [Span(9.05, 9.9)] } }
    func testOldCodec() async throws { try await compare("h264", h264: true) { $0.keys = [KeyPress("⌘K", at: 13)] } }
    func testStillScreen() async throws { try await compare("still", still: 9) { $0.strokes = [Self.line]; $0.keys = [KeyPress("⌘K", at: 15)] } }
    func testNotWorthIt() async throws { try await compare("all", seconds: 5, expectSplice: false) { $0.keys = [KeyPress("⌘K", at: 1), KeyPress("⌘K", at: 2.5), KeyPress("⌘K", at: 4)] } }
}
