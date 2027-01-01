import AppKit
import AVFoundation
import XCTest
@testable import GrabCore

/// The finished video made while recording must look like the one made afterwards.
final class LiveTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-test-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Stored the way macOS delivers the screen.
    static func frame(_ w: Int, _ h: Int, _ luma: UInt8) -> CMSampleBuffer {
        var b: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b); CVPixelBufferLockBaseAddress(b!, [])
        for (p, v) in [(0, Int32(luma)), (1, 128)] { memset(CVPixelBufferGetBaseAddressOfPlane(b!, p)!, v, CVPixelBufferGetBytesPerRowOfPlane(b!, p) * CVPixelBufferGetHeightOfPlane(b!, p)) }
        CVPixelBufferUnlockBaseAddress(b!, [])
        for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] { CVBufferSetAttachment(b!, k, v, .shouldPropagate) }
        return try! CMSampleBuffer(imageBuffer: b!, formatDescription: CMVideoFormatDescription(imageBuffer: b!), sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid))
    }
    /// Records in real time, as macOS delivers it, then compares every moment.
    func record(_ name: String, seconds: Double, size: (Int, Int) = (640, 360), still: Double = .infinity, sound: Bool = true, h264: Bool = false, stamp: Bool = false, compare: Bool = true, events: @escaping (Double) -> ([Stroke], [KeyPress])) async throws -> (ms: Int, r: Recording, finished: Bool, out: URL) {
        let m = dir.appendingPathComponent("\(name).mp4"), o = dir.appendingPathComponent("\(name)-o.mp4"), full = dir.appendingPathComponent("\(name)-f.mp4"), st = stamp ? Stamp(corner: .bottomRight, style: .both, date: Date()) : nil
        let w = try MovieWriter(url: m, width: size.0, height: size.1, h264: h264, fps: 30, systemAudio: sound, mic: sound, dressing: .init(stamp: st))
        let base = CMClockGetTime(CMClockGetHostTimeClock()), n = Int(seconds * 30), frames = (0..<30).map { Self.frame(size.0, size.1, UInt8(40 + $0 * 4)) }
        for i in 0..<n {
            let t = Double(i) / 30, at = base + CMTime(value: CMTimeValue(i), timescale: 30)
            while CMClockGetTime(CMClockGetHostTimeClock()) < at { try await Task.sleep(for: .milliseconds(1)) }
            let (s, k) = events(t); w.show(strokes: s.map { s in var s = s; s.times = s.times.map { $0 + base.seconds }; s.until = s.until.map { $0 + base.seconds }; return s }, keys: k.map { KeyPress($0.text, at: $0.time + base.seconds) })
            if t <= still { w.append(try CMSampleBuffer(copying: frames[i % 30], withNewTiming: [CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: at, decodeTimeStamp: .invalid)]), to: .video) } else { w.tick(at: at) }
            if sound, i % 3 == 0 { w.append(Fake.tone(440, channels: 1, at: at), to: .mic); w.append(Fake.tone(880, channels: 2, at: at), to: .system) }
        }
        let end = base + CMTime(seconds: seconds, preferredTimescale: 600)
        let t0 = Date(), d = try await w.finish(at: end), (s, k) = events(seconds)
        var r = Recording(duration: d, hasMic: w.micSamples > 0, hasSystemAudio: w.systemSamples > 0); r.strokes = s; r.keys = k; r.startedAt = w.startedAt; r.hasStamp = stamp
        let made = w.finished
        try await Exporter.export(master: m, recording: r, to: o, h264: h264, stamp: st, picture: made)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        if let made { XCTAssertFalse(FileManager.default.fileExists(atPath: made.path), "left behind") }
        guard compare else { return (ms, r, made != nil, o) }
        try await Exporter.transcode(master: m, recording: r, to: full, h264: h264, fps: 30, mark: nil, stamp: st) { _ in }
        // Same picture at the middle of every tick, and the same length and sound.
        let a = AVURLAsset(url: o), b = AVURLAsset(url: full), x = AVAssetImageGenerator(asset: a), y = AVAssetImageGenerator(asset: b)
        for g in [x, y] { g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero; g.maximumSize = CGSize(width: 160, height: 90) }
        func gray(_ i: CGImage) -> [Int] { var p = [UInt8](repeating: 0, count: 160 * 90); let c = CGContext(data: &p, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!; c.draw(i, in: CGRect(x: 0, y: 0, width: 160, height: 90)); return p.map(Int.init) }
        // Off by up to a frame is fine where something starts or ends, so neighbours count too.
        var bad: [Double] = []
        for i in stride(from: 3, to: n - 3, by: 4) {
            let t = (Double(i) + 0.5) / 30, p = gray(try await x.image(at: CMTime(seconds: t, preferredTimescale: 6000)).image)
            var best = Int.max
            for d in [0, -1, 1, -2, 2] { let q = gray(try await y.image(at: CMTime(seconds: t + Double(d) / 30, preferredTimescale: 6000)).image); best = min(best, zip(p, q).reduce(0) { $0 + (abs($1.0 - $1.1) > 14 ? 1 : 0) }); if best < 60 { break } }
            if best >= 60 { bad.append(t) }
        }
        if let t = bad.first, let to = ProcessInfo.processInfo.environment["PICTURES"] {
            for (n, g) in [("live", x), ("after", y)] { let i = try await g.image(at: CMTime(seconds: t, preferredTimescale: 6000)).image; try NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(to)/bad-\(name)-\(n).png")) }
        }
        XCTAssertEqual(bad, [], "\(name) differs")
        let da = try await a.load(.duration).seconds, db = try await b.load(.duration).seconds, ta = try await a.loadTracks(withMediaType: .audio).count
        XCTAssertEqual(da, db, accuracy: 0.05); XCTAssertEqual(ta, sound ? 1 : 0)
        return (ms, r, made != nil, o)
    }
    static let keys = [KeyPress("⌘K", at: 1), KeyPress("⇧⌘P", at: 2)]
    func pressed(_ t: Double) -> [KeyPress] { Self.keys.filter { $0.time <= t } }
    /// A box being drawn from 1.0 to 1.5 that is put away at 2.5.
    func box(_ t: Double) -> [Stroke] {
        guard t >= 1 else { return [] }
        let times = (0...15).map { 1 + Double($0) / 30 }.filter { $0 <= t }
        return [Stroke(kind: .box, points: times.map { CGPoint(x: 0.2 + ($0 - 1), y: 0.2 + ($0 - 1)) }, times: times, until: t < 2.5 ? .infinity : 2.5)]
    }
    func testKeys() async throws { let r = try await record("keys", seconds: 4.5) { ([], self.pressed($0)) }; XCTAssertTrue(r.finished) }
    func testStillScreen() async throws { let r = try await record("still", seconds: 4.5, still: 0.4, sound: false) { t in (self.box(t), Self.keys.map { KeyPress($0.text, at: $0.time + 1.8) }.filter { $0.time <= t }) }; XCTAssertTrue(r.finished) }
    func testDrawing() async throws { let r = try await record("box", seconds: 4) { (self.box($0), []) }; XCTAssertTrue(r.finished) }
    func testOldCodecWithTimestamp() async throws { let r = try await record("stamp", seconds: 3, h264: true, stamp: true) { _ in ([], []) }; XCTAssertTrue(r.finished) }
    func testNothingShown() async throws { let r = try await record("plain", seconds: 2) { _ in ([], []) }; XCTAssertFalse(r.finished) }
    func testReadyFast() async throws {
        let r = try await record("retina", seconds: 4.5, size: (3024, 1964), sound: false, compare: false) { ([], self.pressed($0)) }
        XCTAssertTrue(r.finished)
        let t = Date(); try await Exporter.export(master: dir.appendingPathComponent("retina.mp4"), recording: r.r, to: dir.appendingPathComponent("again.mp4"), h264: false)
        print("PERF 4.5 s retina with 2 shortcuts: ready \(r.ms) ms after stopping, made afterwards \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    }
}
