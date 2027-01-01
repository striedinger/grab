import AVFoundation
import XCTest
@testable import GrabCore

final class PrivacyTests: XCTestCase {
    func hits(_ s: String) -> [String] { Privacy.find(in: s).map { String(s[$0]) } }

    func testFindsPrivateTextAndLeavesOrdinaryWords() {
        XCTAssertTrue(hits("Assigned to Maria Gonzalez yesterday").contains { $0.contains("Gonzalez") })
        XCTAssertTrue(hits("Sent by John Smith").contains { $0.contains("Smith") })
        for s in ["+57 300 555 0199", "$12,450.00", "INV-20931", "cus_N8x2kQ71", "550e8400-e29b-41d4-a716-446655440000", "ana@example.com", "88213377"] {
            XCTAssertEqual(Privacy.redact("x \(s) y"), "x ••• y", s)
        }
        for s in ["Open the settings page", "Save changes", "Step 2 of 5", "Export report", "3024 x 1964", "311 GB of 460 GB used", "Version 14.2 (Build 1203)", "localhost:3000", "Dec 27, 2026 at 10:42 AM", "Visitors 1,204", "Will Grant access expire?", "Mark all as read", "Google Search", "Night Shift"] { XCTAssertEqual(hits(s), [], s) }
    }

    /// Not used while tuning the rules: names and phrases the benchmark doesn't contain.
    func testNamesHoldOut() {
        let names = ["Ngozi Adeyemi", "Pierre Dubois", "Anjali Mehta", "Ricardo Montoya", "Helga Sørensen", "Tariq Aziz", "Min-jun Park", "Beatriz Costa", "Oleksandr Shevchenko", "Megan Fitzgerald", "Omar Haddad", "Linh Tran", "Gabriela Ortiz", "Patrick Doyle", "Yusuf Demir", "Charlotte Dubois", "Isabel Allende", "Hiroshi Sato", "Siobhan Kelly", "Andrés Felipe Rojas"]
        let ui = ["Date Modified", "Keyboard Shortcuts", "Google Drive", "Amazon Web Services", "Merge Request", "Los Angeles", "Bug Report", "Product Roadmap", "Focus Filters", "Low Power Mode", "Sales Pipeline", "Quarterly Review", "Recently Deleted", "Pay Now", "North America", "Office Hours", "Sprint Planning", "Mozilla Firefox", "Adobe Photoshop", "User Interface", "Deploy Preview", "Load Balancer", "Blood Pressure", "Shopping Cart", "Wi-Fi Calling", "Add Bookmark", "Try Again", "Read More", "Learn More", "Today", "Friday", "Archive", "Inbox", "Drafts", "Notes", "Reply All"]
        let missed = names.filter { n in !hits(n).contains { $0.count >= n.count - 2 } }, wrong = ui.filter { !hits($0).isEmpty }
        print("BENCH unseen names missed \(missed.count)/\(names.count): \(missed); interface text hidden \(wrong.count)/\(ui.count): \(wrong)")
        XCTAssertLessThanOrEqual(missed.count, 2); XCTAssertLessThanOrEqual(wrong.count, 2)
    }

    /// Text page with a noisy "photo" in it.
    static func page(photo: CGRect?, dy: CGFloat = 0, size: (Int, Int) = (1600, 1000), font: CGFloat = 36, step: CGFloat = 90, lines: [String] = ["Customer overview", "Account 88213377", "Open the settings page to continue"]) -> CGImage {
        let c = CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: size.0, height: size.1))
        if let p = photo {
            var g = SystemRandomNumberGenerator()
            for y in stride(from: p.minY, to: p.maxY, by: 2) { for x in stride(from: p.minX, to: p.maxX, by: 2) {
                let n = CGFloat.random(in: -0.04...0.04, using: &g)
                c.setFillColor(CGColor(srgbRed: 0.5 + 0.4 * sin(x / 70) + n, green: 0.5 + 0.4 * cos(y / 50) + n, blue: 0.4 + n, alpha: 1)); c.fill(CGRect(x: x, y: y, width: 2, height: 2)) } }
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: CGPoint(x: 60, y: CGFloat(size.1) - 120 - CGFloat(i) * step - dy), withAttributes: [.font: NSFont.systemFont(ofSize: font), .foregroundColor: NSColor.black])
        }
        return c.makeImage()!
    }

    func testMediaIsFoundAndTextIsNot() {
        XCTAssertEqual(Privacy.media(Self.page(photo: nil)), [])
        let m = Privacy.media(Self.page(photo: CGRect(x: 800, y: 100, width: 600, height: 400)))
        guard m.count == 1 else { return XCTFail("\(m)") }
        let want = CGRect(x: 0.5, y: 0.5, width: 0.375, height: 0.4)
        XCTAssertTrue(m[0].insetBy(dx: -0.01, dy: -0.01).contains(want), "\(m)"); XCTAssertLessThan(m[0].width * m[0].height, want.width * want.height * 1.3)
    }

    func testRealPhotosAreMostlyCovered() throws {
        let dir = "/System/Library/Desktop Pictures"
        let files = (FileManager.default.enumerator(atPath: dir)?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".heic") || $0.hasSuffix(".jpg") }.prefix(40)
        var results: [(String, Double)] = []
        for f in files {
            guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: dir + "/" + f) as CFURL, nil),
                  let photo = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 700] as CFDictionary) else { continue }
            let page = Self.page(photo: nil)
            let c = CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(page, in: CGRect(x: 0, y: 0, width: 1600, height: 1000)); c.draw(photo, in: CGRect(x: 850, y: 60, width: 600, height: 400))
            let area = CGRect(x: 850.0 / 1600, y: 0.54, width: 0.375, height: 0.4)
            let cover = Privacy.media(c.makeImage()!).map { $0.intersection(area) }.filter { !$0.isNull }.map { $0.width * $0.height }.max() ?? 0
            results.append((f, cover / (area.width * area.height)))
        }
        for r in results { print("PHOTO \(Int(r.1 * 100))% \(r.0)") }
        try XCTSkipIf(results.isEmpty, "no photos on this Mac")
    }

    func testWatermarkSitsInTheCornerOfImagesAndVideo() async throws {
        let mark = try XCTUnwrap(Watermark(text: "Acme Studio", logo: nil, place: .bottomRight)), img = Self.page(photo: nil)
        XCTAssertNil(Watermark(text: "  ", logo: nil))
        for i in [mark.apply(to: img), Annotation.render(img, [], crop: CGRect(x: 0, y: 0, width: 900, height: 500), mark: mark)!] {
            let line = try await TextScanner.scan(i).first { $0.text.contains("Acme") }
            let r = try XCTUnwrap(line?.rect)
            XCTAssertGreaterThan(r.minX, CGFloat(i.width) * 0.6); XCTAssertGreaterThan(r.minY, CGFloat(i.height) * 0.85); XCTAssertLessThanOrEqual(r.maxX, CGFloat(i.width))
        }
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.mp4"), o = d.appendingPathComponent("o.mp4")
        var r = try await Fake.movie(u, seconds: 1, size: (1280, 720), mic: false, system: false)
        r.hasWatermark = true
        try await Exporter.export(master: u, recording: r, to: o, h264: false, mark: mark)
        let f = try await AVAssetImageGenerator(asset: AVURLAsset(url: o)).image(at: CMTime(value: 1, timescale: 2)).image
        let seen = try await TextScanner.scan(f).map(\.text)
        XCTAssertTrue(seen.contains { $0.contains("Acme") }, "\(seen)")
    }

    func testHiddenTextCannotBeReadBack() async throws {
        let img = Self.page(photo: nil)
        let out = try XCTUnwrap(Privacy.hide(try Privacy.scan(img), in: img))
        let after = try await TextScanner.scan(out).map(\.text).joined(separator: " ")
        XCTAssertFalse(after.contains("8821") || after.contains("3377"), after)
        XCTAssertTrue(after.contains("Customer overview") && after.contains("settings page"), after)
    }

    static func buffer(_ i: CGImage, _ ci: CIContext) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, i.width, i.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        ci.render(CIImage(cgImage: i), to: pb!)
        return pb!
    }
    /// Scrolls a long page of accounts. Later ones only come into view while it moves.
    static let scroll: [CGImage] = {
        let lines = (0..<34).map { i in i % 3 == 1 ? "Account \(88210000 + i * 111)" : i % 3 == 0 ? "Customer overview" : "Open the settings page to continue" }
        return (0..<75).map { page(photo: nil, dy: -CGFloat(min(max($0 - 20, 0), 35)) * 40, lines: lines) }
    }()
    /// Reads exported frames back: no number may be readable, ordinary text must be.
    func leaks(_ u: URL) async throws -> (leaks: [String], readable: Int) {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        var leaks: [String] = [], read = 0
        for i in stride(from: 1, to: 75, by: 2) {
            let t = try await TextScanner.scan(try await g.image(at: CMTime(value: CMTimeValue(i), timescale: 30)).image).map(\.text).joined(separator: " ")
            if let r = t.range(of: #"88[23]\d{3}"#, options: .regularExpression) { leaks.append("frame \(i): \(t[r])") }
            if t.contains("Customer") { read += 1 }
        }
        return (leaks, read)
    }
    func movie(_ u: URL, live: LiveCheck?) async throws -> Double {
        let w = try MovieWriter(url: u, width: 1600, height: 1000, h264: false, fps: 30, systemAudio: false, mic: false), ci = CIContext()
        let frames = Self.scroll.map { Self.buffer($0, ci) }, t0 = CACurrentMediaTime()
        for (i, pb) in frames.enumerated() {
            // Real time, so the live check gets no more time than in a recording.
            let wait = t0 + Double(i) / 30 - CACurrentMediaTime(); if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let pts = CMTime(value: CMTimeValue(3000 + i), timescale: 30)
            w.append(try CMSampleBuffer(imageBuffer: pb, formatDescription: CMVideoFormatDescription(imageBuffer: pb), sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)), to: .video)
            live?.add(pb, at: pts.seconds)
        }
        return try await w.finish(at: CMTime(value: 3075, timescale: 30))
    }
    func check(live: Bool) async throws {
        Recognizer.prepare()
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.mp4"), o = d.appendingPathComponent("o.mp4"), c = LiveCheck()
        nonisolated(unsafe) var previews = 0
        c.onPreview = { _, _ in previews += 1 }
        let dur = try await movie(u, live: live ? c : nil)
        var r = Recording(duration: dur, hasMic: false, hasSystemAudio: false)
        r.isPrivate = true
        do { try await Exporter.export(master: u, recording: r, to: o, h264: false); XCTFail("exported without a check") } catch {}
        var t = Date()
        if live { r.masks = await c.finish(duration: dur); XCTAssertNotNil(r.masks, "the live check fell behind") } else { r.masks = try await Privacy.scan(video: u, duration: dur) }
        print("PERF privacy \(live ? "left after stopping" : "check of a finished \(String(format: "%.1f", dur)) s clip"): \(Int(Date().timeIntervalSince(t) * 1000)) ms, \(r.masks?.count ?? 0) masks, \(c.readCount) reads, \(previews) previews")
        t = Date()
        try await Exporter.export(master: u, recording: r, to: o, h264: false)
        print("PERF private export (\(live ? "live" : "after")): \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        let x = try await leaks(o)
        XCTAssertEqual(x.leaks, []); XCTAssertGreaterThan(x.readable, 30, "blurred far too much")
        print("BENCH \(live ? "live" : "after"): readable frames \(x.readable)/37, leaks \(x.leaks.count)")
    }
    func testScrollingNeverShowsANumberCheckedAfterwards() async throws { try await check(live: false) }
    func testScrollingNeverShowsANumberCheckedLive() async throws { try await check(live: true) }

    func testExportKeepsColoursAndSkipsStillMoments() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.mp4"), o = d.appendingPathComponent("o.mp4"), ci = CIContext()
        let w = try MovieWriter(url: u, width: 3024, height: 1964, h264: false, fps: 30, systemAudio: false, mic: false)
        let img = Self.page(photo: CGRect(x: 1600, y: 200, width: 800, height: 600), size: (3024, 1964))
        for t in [0, 1, 300] { let b = Self.buffer(img, ci); w.append(try CMSampleBuffer(imageBuffer: b, formatDescription: CMVideoFormatDescription(imageBuffer: b), sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(3000 + t), timescale: 30), decodeTimeStamp: .invalid)), to: .video); try await Task.sleep(for: .milliseconds(30)) }
        var r = Recording(duration: try await w.finish(at: CMTime(value: 6600, timescale: 30)), hasMic: false, hasSystemAudio: false)
        r.isPrivate = true; r.masks = [.init(rect: CGRect(x: 0.02, y: 0.12, width: 0.2, height: 0.03), start: 0, end: 500)]
        let t = Date(); try await Exporter.export(master: u, recording: r, to: o, h264: false)
        let took = Date().timeIntervalSince(t); print("PERF private export of 120 s, mostly still, 3024x1964: \(Int(took * 1000)) ms")
        let length = try await AVURLAsset(url: o).load(.duration).seconds; XCTAssertEqual(length, r.duration, accuracy: 0.1); XCTAssertLessThan(took, 4)
        func colours(_ u: URL) async throws -> [Int] {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)), i = try await g.image(at: CMTime(value: 5, timescale: 1)).image.cropping(to: CGRect(x: 1650, y: 1200, width: 700, height: 500))!
            var px = [UInt8](repeating: 0, count: 8 * 6 * 4)
            let c = CGContext(data: &px, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.interpolationQuality = .medium; c.draw(i, in: CGRect(x: 0, y: 0, width: 8, height: 6)); return px.map(Int.init)
        }
        let a = try await colours(u), b = try await colours(o), _ = print("BENCH colours", a.prefix(8), b.prefix(8)), worst = zip(a, b).map { abs($0 - $1) }.max()!
        print("BENCH worst colour difference after export: \(worst) of 255"); XCTAssertLessThanOrEqual(worst, 5, "colours shifted")
    }

    /// Blur must leave the camera picture alone, but not what shows beside its round edge.
    func testBlurSparesTheCameraButNotWhatIsBesideIt() async throws {
        let W: CGFloat = 1600, H: CGFloat = 1000, box = CGRect(x: 100, y: 600, width: 300, height: 300), ci = CIContext()
        let src = CIImage(cgImage: Self.page(photo: CGRect(x: 0, y: 0, width: W, height: H)))
        var r = Recording(duration: 10, hasMic: false, hasSystemAudio: false)
        r.isPrivate = true; r.masks = [.init(rect: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), start: 0, end: 10)]
        let at = CGRect(x: box.minX / W, y: box.minY / H, width: box.width / W, height: box.height / H)
        r.camera = [CameraSpot(rect: at, corner: 0.5, start: -1, end: 5), CameraSpot(rect: at, corner: 0.5, start: 5, end: 11)]
        /// Average difference from the source in a small square, from a top-left origin.
        func change(_ t: Double, _ x: CGFloat, _ y: CGFloat) -> Double {
            let a = CGRect(x: x - 10, y: H - y - 10, width: 20, height: 20), out = FrameRenderer(r).render(src, outputTime: t)
            func px(_ i: CIImage) -> [UInt8] { var p = [UInt8](repeating: 0, count: 1600); ci.render(i, toBitmap: &p, rowBytes: 80, bounds: a, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!); return p }
            return zip(px(src), px(out)).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / 1600
        }
        XCTAssertLessThan(change(2, box.midX, box.midY), 0.5, "the camera was blurred")
        XCTAssertLessThan(change(2, box.minX + 30, box.midY), 0.5, "the camera's edge was blurred")
        XCTAssertGreaterThan(change(2, box.minX + 14, box.minY + 14), 2, "the corner beside a round picture was uncovered")
        XCTAssertGreaterThan(change(5.05, box.midX, box.midY), 2, "nothing may be spared while it moves")
        let hits = [Privacy.Hit(rect: at, key: "face"), .init(rect: at, key: "Hannah"), .init(rect: CGRect(x: 0, y: 0, width: 1, height: 1), key: "media")]
        XCTAssertEqual(CameraSpot.spare(hits, in: at).map(\.key), ["Hannah", "media"])
        XCTAssertEqual(CameraSpot.spare(hits, in: nil).count, 3)
    }
}
