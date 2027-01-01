import AppKit
import AVFoundation
import CoreImage
import XCTest
@testable import GrabCore

/// Scrolling capture, shortcuts, the cleaned voice and the blurred room.
final class StudioTests: XCTestCase {
    /// A page of `rows` numbered lines, 44 pixels apart.
    static func page(_ w: Int, rows: Int) -> [UInt8] {
        let h = rows * 44
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        for i in 0..<rows where i % 9 != 5 { NSAttributedString(string: "Row \(1000 + i) of the page, item \(i * 7919 % 9973)", attributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 30, y: CGFloat(i * 44 + 8))) }
        NSGraphicsContext.restoreGraphicsState()
        return px
    }
    /// What a window of height `h` shows at a scroll position, with bars and a sidebar that stay.
    static func view(_ page: [UInt8], _ w: Int, _ h: Int, at y: Int, head: Int = 0, foot: Int = 0, side: Int = 0, tick: Int = 0) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w + side, h, kCVPixelFormatType_32BGRA, nil, &pb)
        CVPixelBufferLockBaseAddress(pb!, []); defer { CVPixelBufferUnlockBaseAddress(pb!, []) }
        let p = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self), s = CVPixelBufferGetBytesPerRow(pb!), count = page.count / (w * 4)
        for r in 0..<h {
            for x in 0..<side { let on = r < 300 && (x / 9 + r / 13) % 3 == 0; let v: UInt8 = on ? 60 : 225; for k in 0..<4 { p[r * s + x * 4 + k] = v } }
            let to = p + r * s + side * 4
            if r < head { for x in 0..<(w * 4) { to[x] = UInt8(40 + (x / 40 + r / 6) % 5 * 20) } } else if r >= h - foot { for x in 0..<(w * 4) { to[x] = UInt8(90 + (x / 52 + r / 5 + tick * (r > h - foot / 2 ? 1 : 0)) % 4 * 25) } } else {
                let q = y + r - head
                page.withUnsafeBufferPointer { f in if q < count { _ = memcpy(to, f.baseAddress! + q * w * 4, w * 4) } }
            }
        }
        return pb!
    }
    static func bytes(_ i: CGImage) -> [UInt8] { [UInt8](i.dataProvider!.data! as Data) }

    func testScrollingJoinsWithoutASeam() throws {
        let w = 900, h = 700, page = Self.page(w, rows: 90), total = page.count / (w * 4)
        for (name, head, foot, side) in [("plain", 0, 0, 0), ("bars", 64, 50, 0), ("bars and sidebar", 64, 50, 180)] {
            let s = Stitcher(), inside = h - head - foot, end = total - inside
            var y = 0, k = 0
            XCTAssertEqual(s.add(Self.view(page, w, h, at: 0, head: head, foot: foot, side: side)), .still)
            // Uneven steps, with a stop and a bit of going back, as people scroll.
            for d in [3, 17, 80, 0, 240, 390, -120, 61, 333] + Array(repeating: 287, count: 40) where y < end {
                y = min(end, max(0, y + d)); k += 1
                let step = s.add(Self.view(page, w, h, at: y, head: head, foot: foot, side: side))
                XCTAssertEqual(step, d == 0 ? .still : .moved, "\(name) step \(k)")
            }
            let i = try XCTUnwrap(s.image()), got = Self.bytes(i)
            XCTAssertEqual(i.height, total + head + foot, name)
            var wrong = 0
            for r in 0..<min(total, i.height - head) where got[((r + head) * (w + side) + side) * 4..<((r + head + 1) * (w + side)) * 4] != page[(r * w * 4)..<((r + 1) * w * 4)] { wrong += 1 }
            XCTAssertEqual(wrong, 0, "\(name): rows that differ from the page")
            if side > 0 { XCTAssertEqual(got[((i.height - 200) * (w + side) + 20) * 4], 225, "the sidebar's background goes on") }
        }
    }
    /// Something beside the page, like a clock or another window, may change at any time.
    func testScrollingIgnoresWhatChangesBesideThePage() throws {
        let w = 900, h = 800, page = Self.page(w, rows: 60), total = 60 * 44, s = Stitcher(), inside = h - 60 - 200
        var y = 0, k = 0
        _ = s.add(Self.view(page, w, h, at: 0, head: 60, foot: 200, side: 150))
        while y < total - inside { y = min(total - inside, y + 52); k += 1; _ = s.add(Self.view(page, w, h, at: y, head: 60, foot: 200, side: 150, tick: k / 5)) }
        let i = try XCTUnwrap(s.image()), got = Self.bytes(i); XCTAssertEqual(i.height, total + 260)
        let wrong = (0..<min(total, i.height - 60)).filter { r in got[((r + 60) * (w + 150) + 150) * 4..<((r + 61) * (w + 150)) * 4] != page[(r * w * 4)..<((r + 1) * w * 4)] }.count
        XCTAssertEqual(wrong, 0)
    }
    func testTimestampStaysInItsCornerAndRuns() async throws {
        let W = 1200, H = 800, c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H)); let page = c.makeImage()!
        func inked(_ i: CGImage) -> CGRect {   // what is no longer white
            let k = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            k.draw(i, in: CGRect(x: 0, y: 0, width: W, height: H)); let p = k.data!.assumingMemoryBound(to: UInt8.self)
            var r = CGRect.null
            for y in 0..<H { for x in 0..<W where p[(y * W + x) * 4] < 250 { r = r.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
            return r
        }
        let when = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 15, minute: 9, second: 26))!
        for corner in Stamp.Corner.allCases {
            let s = Stamp(corner: corner, date: when), out = try XCTUnwrap(Annotation.render(page, [], stamp: s)), r = inked(out)
            XCTAssertTrue(s.box(in: CGSize(width: W, height: H)).insetBy(dx: -2, dy: -2).contains(r), corner.title)
            XCTAssertEqual(r.midX < 600, corner.isLeft); XCTAssertEqual(r.midY < 400, corner.isTop)
            let lines = try await TextScanner.scan(out), text = lines.map(\.text).joined(separator: " ")
            XCTAssertTrue(text.contains("2026") && text.contains("09"), "\(corner.title) reads \(text)")
            XCTAssertEqual(lines.flatMap(\.sensitive).count, 0, "a date is not private info")
            // A watermark in the same corner moves out of the way.
            let mark = Watermark(text: "Confidential", logo: nil, place: .init(rawValue: corner.rawValue)!)!, both = try XCTUnwrap(Annotation.render(page, [], mark: mark, stamp: s))
            let read = try await TextScanner.scan(both).map(\.text).joined(separator: " "); XCTAssertTrue(read.contains("Confidential") && read.contains("2026"), read)
        }
        // After cropping it is in the corner of what is left, and tiny pictures still hold it.
        let cut = try XCTUnwrap(Annotation.render(page, [], crop: CGRect(x: 100, y: 100, width: 90, height: 60), stamp: Stamp(date: when))); XCTAssertEqual(cut.width, 90)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 90, height: 60).contains(Stamp(date: when).box(in: CGSize(width: 90, height: 60))))
        // On video it runs, and skips what was cut out.
        var v = Recording(duration: 60, hasMic: false, hasSystemAudio: false); v.startedAt = when; v.hasStamp = true; v.cuts = [Span(5, 35)]
        XCTAssertTrue(v.needsVideoRender)
        let f = FrameRenderer(v, stamp: Stamp(style: .time, date: Date())), ci = CIImage(cgImage: page), x = CIContext()
        for (t, wanted) in [(0.2, ":26"), (1.2, ":27"), (6.5, "10:02")] as [(Double, String)] {
            let i = try XCTUnwrap(x.createCGImage(f.render(ci, outputTime: t), from: ci.extent)), text = try await TextScanner.scan(i).map(\.text).joined()
            XCTAssertTrue(text.contains(wanted), "at \(t) it reads \(text)")
        }
        XCTAssertEqual(f.look(at: 0.1), f.look(at: 0.8)); XCTAssertNotEqual(f.look(at: 0.8), f.look(at: 1.1))
        XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(v)), v)
    }
    func testMarksUseTheirColor() throws {
        let W = 600, H = 400, c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func at(_ i: CGImage, _ x: Int, _ y: Int) -> [Int] { let d = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            d.draw(i, in: CGRect(x: 0, y: 0, width: W, height: H)); let p = d.data!.assumingMemoryBound(to: UInt8.self); return (0..<3).map { Int(p[(y * W + x) * 4 + $0]) } }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H)); let page = c.makeImage()!
        for (name, ink) in Ink.all {
            let want = [ink.rgb >> 16, ink.rgb >> 8 & 255, ink.rgb & 255]
            let a = try XCTUnwrap(Annotation.render(page, [Annotation(tool: .arrow, points: [CGPoint(x: 100, y: 200), CGPoint(x: 500, y: 200)], color: ink)]))
            for (g, w) in zip(at(a, 200, 200), want) { XCTAssertEqual(Double(g), Double(w), accuracy: 3, "\(name) screenshot") }
            var r = Recording(duration: 3, hasMic: false, hasSystemAudio: false)
            r.strokes = [Stroke(kind: .arrow, points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)], times: [0, 0], until: 2, color: ink)]
            let v = try XCTUnwrap(CIContext().createCGImage(FrameRenderer(r).render(CIImage(cgImage: page), outputTime: 1), from: CGRect(x: 0, y: 0, width: W, height: H)))
            for (g, w) in zip(at(v, 480, 200), want) { XCTAssertEqual(Double(g), Double(w), accuracy: 3, "\(name) video") }
            XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(r)), r)
            // Black text under any highlighter keeps far more contrast than it needs.
            let h = try XCTUnwrap(Annotation.render(page, [Annotation(tool: .highlight, points: [.zero, CGPoint(x: 600, y: 400)], color: ink)])); XCTAssertGreaterThan(at(h, 50, 50).max()!, 110, name)
        }
        // Recordings from before still open, in red.
        let old = try JSONDecoder().decode(Stroke.self, from: Data(#"{"id":"\#(UUID().uuidString)","kind":"box","points":[[0,0],[1,1]],"times":[0,1]}"#.utf8)); XCTAssertEqual(old.ink, .red)
        XCTAssertTrue(Ink(0xFFFFFF).isLight && Ink.marker.isLight); XCTAssertFalse(Ink.red.isLight)
    }
    func testScrollingTooFastRecovers() throws {
        let w = 900, h = 600, page = Self.page(w, rows: 80), s = Stitcher()
        _ = s.add(Self.view(page, w, h, at: 0)); XCTAssertEqual(s.add(Self.view(page, w, h, at: 200)), .moved)
        XCTAssertEqual(s.add(Self.view(page, w, h, at: 1500)), .lost)
        XCTAssertEqual(s.add(Self.view(page, w, h, at: 500)), .moved)
        XCTAssertEqual(s.add(Self.view(page, w, h, at: 900)), .moved)
        let i = try XCTUnwrap(s.image()); XCTAssertEqual(i.height, 1500)
        XCTAssertTrue(Self.bytes(i) == Array(page[0..<(1500 * w * 4)]))
    }
    func testScrollingUpAlsoWorks() throws {
        let w = 900, h = 600, page = Self.page(w, rows: 60), s = Stitcher()
        for y in [1000, 800, 500, 260, 0] { _ = s.add(Self.view(page, w, h, at: y)) }
        let i = try XCTUnwrap(s.image()); XCTAssertEqual(i.height, 1600)
        XCTAssertTrue(Self.bytes(i) == Array(page[0..<(1600 * w * 4)]))
    }
    func testScrollingKeepsUp() throws {
        let w = 3024, h = 1900, page = Self.page(w, rows: 200), s = Stitcher(), views = (0..<12).map { Self.view(page, w, h, at: $0 * 400) }
        let t = CACurrentMediaTime(); views.forEach { _ = s.add($0) }
        print("BENCH joining full screen frames: \(Int((CACurrentMediaTime() - t) / 12 * 1000)) ms each")
        XCTAssertEqual(s.height, h + 11 * 400)
    }
    /// A number that is far down a very tall page is hidden like any other.
    func testTallPagesAreHiddenAllTheWayDown() throws {
        let w = 1000, h = 9000
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        let ys = stride(from: 40, to: h - 40, by: 118).map { $0 }
        for (n, y) in ys.enumerated() { NSAttributedString(string: "Card 4242 4242 4242 \(1000 + n)", attributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 40, y: y)) }
        NSGraphicsContext.restoreGraphicsState()
        let hits = try Privacy.read(c.makeImage()!).hits.map { CGRect(x: $0.rect.minX * 1000, y: $0.rect.minY * 9000, width: $0.rect.width * 1000, height: $0.rect.height * 9000) }
        let missed = ys.filter { y in !hits.contains { $0.contains(CGPoint(x: 260, y: y + 15)) } }
        XCTAssertEqual(missed, [])
    }

    func testShortcutsAreShownCountedAndGone() async throws {
        let s = KeyPress.shows([KeyPress("⌘K", at: 1), KeyPress("⌘Z", at: 4), KeyPress("⌘Z", at: 4.4), KeyPress("⇧⌘P", at: 5)])
        XCTAssertEqual(s.map(\.text), ["⌘K", "⌘Z", "⌘Z ×2", "⇧⌘P"]); XCTAssertEqual(s[0].span, Span(1, 2.6)); XCTAssertEqual(s[1].span.end, 4.4)
        XCTAssertEqual(KeyPress.caps("⇧⌘P"), ["⇧", "⌘", "P"]); XCTAssertEqual(KeyPress.caps("⌘Z ×2"), ["⌘", "Z", "×2"])
        var r = Recording(duration: 5, hasMic: false, hasSystemAudio: false)
        let page = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720)), c = CIContext()
        func dark(_ t: Double) -> Bool { var p = [UInt8](repeating: 0, count: 4); c.render(FrameRenderer(r).render(page, outputTime: t), toBitmap: &p, rowBytes: 4, bounds: CGRect(x: 640, y: 42, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!); return p[0] < 200 }
        XCTAssertFalse(r.needsVideoRender)
        r.keys = [KeyPress("⌘K", at: 1)]
        XCTAssertTrue(r.needsVideoRender); XCTAssertFalse(dark(0.5)); XCTAssertTrue(dark(1.5)); XCTAssertFalse(dark(3))
        r.showKeys = false; XCTAssertFalse(dark(1.5)); XCTAssertFalse(r.needsVideoRender)
        XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(r)), r)
    }

    /// Speech with a hiss under it, quiet at first and then loud.
    func testVoiceIsCleanEvenAndInSync() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let say = Process(); say.executableURL = URL(fileURLWithPath: "/usr/bin/say"); say.arguments = ["-o", dir.path + "/s.wav", "--data-format=LEF32@48000", "First I open the settings page. [[slnc 1500]] Then I choose the plan and press save."]
        try say.run(); say.waitUntilExit()
        let f = try AVAudioFile(forReading: dir.appendingPathComponent("s.wav")), b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!; try f.read(into: b)
        let voice = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))), n = voice.count, start = 0.3
        let gap = (n / 4..<n * 3 / 4 - 24000).min { a, c in voice[a..<(a + 200)].reduce(0) { $0 + abs($1) } < voice[c..<(c + 200)].reduce(0) { $0 + abs($1) } }!
        var g = SystemRandomNumberGenerator()
        let noisy = voice.enumerated().map { $1 * ($0 < gap ? 0.06 : 0.6) + Float.random(in: -0.012...0.012, using: &g) }
        let duration = start + Double(n) / 48000 + 0.4, out = dir.appendingPathComponent("v.m4a"), c = try VoiceCleaner()
        for i in stride(from: 0, to: n, by: 960) { c.add(Array(noisy[i..<min(n, i + 960)]), at: start + Double(i) / 48000) }
        let t = CACurrentMediaTime(); try await c.finish(duration: duration, to: out); print("BENCH voice: \(Int((CACurrentMediaTime() - t) * 1000)) ms for \(String(format: "%.1f", duration)) s")
        let o = try AVAudioFile(forReading: out), ob = AVAudioPCMBuffer(pcmFormat: o.processingFormat, frameCapacity: AVAudioFrameCount(o.length))!; try o.read(into: ob)
        let got = Array(UnsafeBufferPointer(start: ob.floatChannelData![0], count: Int(ob.frameLength)))
        XCTAssertEqual(Double(got.count) / 48000, duration, accuracy: 0.001)
        XCTAssertLessThan(got.map(abs).max()!, 0.98)
        func rms(_ a: ArraySlice<Float>) -> Float { sqrt(a.reduce(0) { $0 + $1 * $1 } / Float(max(1, a.count))) }
        let s0 = Int(start * 48000)
        // In step with what was said, to within two milliseconds.
        var best = (0, -Float.infinity)
        for lag in stride(from: -2400, through: 2400, by: 12) { var s: Float = 0; for i in stride(from: gap + 30000, to: n - 4800, by: 7) { s += voice[i] * got[i + s0 + lag] }; if s > best.1 { best = (lag, s) } }
        XCTAssertLessThan(abs(best.0), 96)
        let hush = gap + 100 + s0; XCTAssertLessThan(rms(got[hush..<(hush + 9600)]), 0.002, "the pause is silent")
        let quiet = 20 * log10(rms(got[s0..<(gap + s0)])), loud = 20 * log10(rms(got[(gap + s0 + 48000)..<(n + s0)]))
        print("BENCH voice: was 20 dB apart, now \(quiet) and \(loud) dB")
        XCTAssertLessThan(abs(quiet - loud), 6)

        // And it is what ends up in the video.
        let u = dir.appendingPathComponent("m.mp4"), done = dir.appendingPathComponent("o.mp4")
        var r = try await Fake.movie(u, seconds: 2, mic: true, system: false)
        try await VoiceCleaner.clean(master: u, duration: r.duration, to: VoiceCleaner.url(for: u))   // a plain tone is not a voice
        func level(_ x: URL) async throws -> Float {
            let a = AVURLAsset(url: x), rd = try AVAssetReader(asset: a), to = AVAssetReaderTrackOutput(track: try await a.loadTracks(withMediaType: .audio)[0], outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000])
            rd.add(to); rd.startReading(); var all: [Float] = []; while let sb = to.copyNextSampleBuffer() { all += Audio.mono(sb) ?? [] }; return rms(all[(all.count / 2)...])
        }
        try await Exporter.export(master: u, recording: r, to: done, h264: false); let before = try await level(done)
        r.hasCleanVoice = true; try await Exporter.export(master: u, recording: r, to: done, h264: false); let after = try await level(done)
        print("BENCH a tone before and after: \(before) \(after)"); XCTAssertNotEqual(before, after, accuracy: 0.02)
        let d = try await AVURLAsset(url: done).load(.duration).seconds; XCTAssertEqual(d, r.duration, accuracy: 0.05)
    }

    func testEmptyRoomIsBlurredCompletely() throws {
        let i = CIFilter(name: "CIStripesGenerator", parameters: ["inputColor0": CIColor.white, "inputColor1": CIColor.black, "inputWidth": 12])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 1600, height: 1000)), o = RoomBlur().apply(to: i), c = CIContext()
        XCTAssertEqual(o.extent, i.extent)
        func contrast(_ x: CIImage) -> Int { var p = [UInt8](repeating: 0, count: 600 * 4); c.render(x, toBitmap: &p, rowBytes: 2400, bounds: CGRect(x: 60, y: 880, width: 600, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!); let r = stride(from: 0, to: 2400, by: 4).map { Int(p[$0]) }; return r.max()! - r.min()! }
        print("BENCH room contrast \(contrast(i)) to \(contrast(o))"); XCTAssertLessThan(contrast(o), contrast(i) / 2)
    }
}
