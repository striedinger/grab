import AVFoundation
import CoreImage
import XCTest
@testable import GrabCore

/// Synthetic frames and audio, so these run without screen or microphone access.
enum Fake {
    static func frame(_ w: Int, _ h: Int, gray: UInt8, at t: CMTime) -> CMSampleBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        memset(CVPixelBufferGetBaseAddress(pb!)!, Int32(gray), CVPixelBufferGetDataSize(pb!))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return try! CMSampleBuffer(imageBuffer: pb!, formatDescription: CMVideoFormatDescription(imageBuffer: pb!),
                                   sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: t, decodeTimeStamp: .invalid))
    }
    static func tone(_ hz: Double, channels: UInt32, at t: CMTime, frames: Int = 4800) -> CMSampleBuffer {
        let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false)!
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames))!
        b.frameLength = b.frameCapacity
        for c in 0..<Int(channels) { for i in 0..<frames { b.floatChannelData![c][i] = Float(sin(2 * .pi * hz * (t.seconds + Double(i) / 48_000)) * 0.4) } }
        var sb: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: f.formatDescription,
                             sampleCount: frames, sampleTimingEntryCount: 1,
                             sampleTimingArray: [CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: t, decodeTimeStamp: .invalid)],
                             sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sb)
        CMSampleBufferSetDataBufferFromAudioBufferList(sb!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: b.audioBufferList)
        return sb!
    }
    static func movie(_ url: URL, seconds: Double, size: (Int, Int) = (640, 360), mic: Bool, system: Bool, h264: Bool = false, stillAfter: Double = .infinity) async throws -> Recording {
        let w = try MovieWriter(url: url, width: size.0, height: size.1, h264: h264, fps: 30, systemAudio: system, mic: mic)
        let base = CMTime(seconds: 1000, preferredTimescale: 48_000)
        for i in 0..<Int(seconds * 30) {
            let t = Double(i) / 30, at = base + CMTime(value: CMTimeValue(i), timescale: 30)
            if t <= stillAfter { w.append(frame(size.0, size.1, gray: UInt8(40 + i % 100), at: at), to: .video) }
            if i % 3 == 0 {
                if mic { w.append(tone(440, channels: 1, at: at), to: .mic) }
                if system { w.append(tone(880, channels: 2, at: at), to: .system) }
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        let d = try await w.finish(at: base + CMTime(seconds: seconds, preferredTimescale: 600))
        return Recording(duration: d, hasMic: w.micSamples > 0, hasSystemAudio: w.systemSamples > 0)
    }
}

final class MediaTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func pixel(_ url: URL, _ t: Double, _ x: CGFloat, _ y: CGFloat) async throws -> (Int, Int, Int) {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        let i = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        var p = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(i, in: CGRect(x: -x * CGFloat(i.width), y: -(1 - y) * CGFloat(i.height), width: CGFloat(i.width), height: CGFloat(i.height)))
        return (Int(p[0]), Int(p[1]), Int(p[2]))
    }

    func testStillScreenKeepsFullDuration() async throws {
        let u = dir.appendingPathComponent("a.mp4")
        let r = try await Fake.movie(u, seconds: 3, mic: true, system: false, stillAfter: 0.5)
        XCTAssertEqual(r.duration, 3, accuracy: 0.05)
        let a = AVURLAsset(url: u)
        let v = try await a.loadTracks(withMediaType: .video)[0].load(.timeRange)
        XCTAssertEqual(v.duration.seconds, 3, accuracy: 0.1)
        XCTAssertFalse(r.needsVideoRender || r.needsAudioMix)
    }

    func testTwoAudioTracksBecomeOneWithoutTouchingVideo() async throws {
        let u = dir.appendingPathComponent("a.mp4"), o = dir.appendingPathComponent("o.mp4")
        let r = try await Fake.movie(u, seconds: 2, mic: true, system: true)
        XCTAssertTrue(r.needsAudioMix); XCTAssertFalse(r.needsVideoRender)
        try await Exporter.export(master: u, recording: r, to: o, h264: false)
        let a = AVURLAsset(url: o)
        let n = try await a.loadTracks(withMediaType: .audio).count, d = try await a.load(.duration).seconds
        XCTAssertEqual(n, 1); XCTAssertEqual(d, 2, accuracy: 0.1)
    }

    func testHighlightsAndCutsLandInTheRightPlace() async throws {
        let u = dir.appendingPathComponent("a.mp4"), o = dir.appendingPathComponent("o.mp4")
        var r = try await Fake.movie(u, seconds: 5, mic: true, system: true)
        // Horizontal line at 25% height drawn at 2s; the first second is cut away.
        r.strokes = [Stroke(kind: .freehand, points: [CGPoint(x: 0.2, y: 0.25), CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.8, y: 0.25)], times: [2, 2.05, 2.1])]
        r.cuts = [Span(0, 1)]
        try await Exporter.export(master: u, recording: r, to: o, h264: true)
        let d = try await AVURLAsset(url: o).load(.duration).seconds
        XCTAssertEqual(d, 4, accuracy: 0.1)
        let on = try await pixel(o, 1.5, 0.5, 0.25), mirrored = try await pixel(o, 1.5, 0.5, 0.75), before = try await pixel(o, 0.7, 0.5, 0.25)
        XCTAssertGreaterThan(on.0 - on.2, 90, "highlight missing: \(on)")
        XCTAssertLessThan(abs(mirrored.0 - mirrored.2), 20, "highlight is upside down")
        XCTAssertLessThan(abs(before.0 - before.2), 20, "highlight appears too early")
    }

    func testCaptionsZoomAndCancel() async throws {
        let u = dir.appendingPathComponent("a.mp4"), o = dir.appendingPathComponent("o.mp4")
        var r = try await Fake.movie(u, seconds: 3, mic: false, system: false)
        r.words = [Word(id: 0, text: "Hello there", start: 0.5, end: 1)]
        r.clicks = [Click(point: CGPoint(x: 0.1, y: 0.1), time: 1)]
        r.showCaptions = true; r.autoZoom = true; r.showClicks = true
        try await Exporter.export(master: u, recording: r, to: o, h264: false)
        let plain = try await pixel(o, 0.8, 0.02, 0.92), box = try await pixel(o, 0.8, 0.5, 0.94)
        XCTAssertGreaterThan(plain.0, 40); XCTAssertNotEqual(box.0, plain.0)

        let job = Task { [r] in try await Exporter.export(master: u, recording: r, to: self.dir.appendingPathComponent("c.mp4"), h264: false) }
        job.cancel()
        do { try await job.value; XCTFail("cancel was ignored") } catch {}
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["a.mp4", "o.mp4"], "temporary files left behind")
    }

    func testMuteSilencesInPlace() {
        let b = Fake.tone(440, channels: 1, at: .zero)
        XCTAssertGreaterThan(Audio.level(b), 0.5)
        Audio.silence(b)
        XCTAssertEqual(Audio.level(b), 0)
    }

    static func page(_ lines: [String]) -> CGImage {
        let c = CGContext(data: nil, width: 1200, height: 100 + lines.count * 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        for (i, l) in lines.enumerated() { (l as NSString).draw(at: CGPoint(x: 50, y: c.height - 90 - i * 80), withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black]) }
        return c.makeImage()!
    }

    func testRedactionCoversOnlyTheSecret() async throws {
        let img = Self.page(["Billing settings", "Contact ana@example.com today"])
        let lines = try await TextScanner.scan(img)
        XCTAssertEqual(lines.count, 2)
        let hits = lines.flatMap(\.sensitive)
        XCTAssertEqual(hits.count, 1)
        let out = Annotation.render(img, hits.map { Annotation(tool: .redact, points: [$0.origin, CGPoint(x: $0.maxX, y: $0.maxY)]) })!
        let after = try await TextScanner.scan(out).map(\.text).joined(separator: " ")
        XCTAssertFalse(after.contains("example")); XCTAssertTrue(after.contains("Contact")); XCTAssertTrue(after.contains("Billing"))
    }

    func testEveryToolDrawsWhereItShould() {
        let img = Self.page(["x"])
        for tool in Annotation.Tool.allCases where tool != .blur {
            let a = Annotation(tool: tool, points: [CGPoint(x: 600, y: 20), CGPoint(x: 900, y: 60)], text: "Hi")
            XCTAssertNotEqual(Annotation.render(img, [a])!.dataProvider!.data! as Data, Annotation.render(img, [])!.dataProvider!.data! as Data, tool.rawValue)
        }
        let c = Annotation.render(img, [], crop: CGRect(x: 10, y: 10, width: 200, height: 50))!
        XCTAssertEqual(c.width, 200); XCTAssertEqual(c.height, 50)
    }
}
