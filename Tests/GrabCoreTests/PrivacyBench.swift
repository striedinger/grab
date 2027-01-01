import AppKit
import Vision
import XCTest
@testable import GrabCore

/// Realistic Retina screens with known answers. `*text*` marks what must be hidden.
enum Bench {
    struct Screen { var name: String, image: CGImage, secret: [(String, CGRect)], plain: [(String, CGRect)] }

    static let screens: [(String, Bool, CGFloat, [String])] = [
        ("messages", false, 26, ["Messages", "*Hannah Reimers*    5:12 PM", "Guess I'll just get everyone else sick too", "*Mateo Alvarez*    Yesterday", "Are you coming on the 30th?", "*+1 (941) 555-0128*    4:18 PM", "When do I get to see you", "*Alyssa Aguilo*    2:21 PM", "Waited in line for 25 mins", "Search", "New Message"]),
        ("crm", false, 26, ["Customers    Export    Filter", "Name    Email    Plan    Balance", "*Priya Raman*    *priya.raman@acme.io*    Team    *$12,450.00*", "*Lucas Meyer*    *lucas@northwind.co*    Free    *$0.00*", "*Sofía Hernández*    *sofia.h@example.com*    Enterprise    *$98,120.55*", "*Wei Zhang*    *wei.zhang@contoso.cn*    Team    *$4,300.00*", "Showing 4 of 128 customers", "Last updated Dec 27, 2026 at 10:42 AM"]),
        ("terminal", true, 24, ["$ git status", "On branch main", "Your branch is up to date with 'origin/main'.", "$ export API_KEY=*sk-proj-Ab12Cd34Ef56Gh78Ij90*", "$ curl -H \"Authorization: Bearer *eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0*\"", "Listening on localhost:3000", "Compiled successfully in 1.2s (204 modules)", "User id *550e8400-e29b-41d4-a716-446655440000*"]),
        ("settings", false, 26, ["General", "Software Update    macOS 27.0.1", "Storage    311 GB of 460 GB used", "Display    3024 x 1964", "Account    *Olivia Bennett*", "Phone    *+57 300 555 0199*", "Card ending    *4242 4242 4242 4242*", "Turn on Night Shift", "Open Privacy & Security", "Version 14.2 (Build 1203)"]),
        ("dark-issues", true, 26, ["Issues    Pull Requests    Actions", "Fix crash when opening the editor", "Assigned to *Daniel Okafor*", "Reviewed by *Emma Lindqvist* and *Carlos Ruiz*", "Milestone Q4 2026", "Step 2 of 5", "3 comments    12 commits    98% coverage", "Invoice *INV-20931887*", "Order number *88213377*", "Save changes"]),
        ("small-light", false, 20, ["Dashboard    Reports    Team    Help", "Welcome back, *Noah*", "Visitors 1,204    Bounce rate 42%", "Top referrer Google Search", "Contact *Fatima Al-Sayed* for access", "SSN *078-05-1120*", "Meeting with *Jorge Castillo* at 3:30 PM", "May report is ready", "Will Grant access expire?", "Mark all as read"]),
    ]

    static func make(_ s: (String, Bool, CGFloat, [String])) -> Screen {
        let w = 1600, h = 1100, (name, dark, size, lines) = s
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: dark ? 0.11 : 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        let font = name == "terminal" ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
        let at: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(white: dark ? 0.92 : 0.1, alpha: 1)]
        var out = Screen(name: name, image: c.makeImage()!, secret: [], plain: [])
        for (i, line) in lines.enumerated() {
            let y = CGFloat(h) - 90 - CGFloat(i) * size * 3.2
            var x: CGFloat = 60
            for (n, col) in line.components(separatedBy: "    ").enumerated() {
                if n > 0 { x = max(x + 40, 60 + CGFloat(n) * 380) }
                for (k, part) in col.components(separatedBy: "*").enumerated() where !part.isEmpty {
                    let t = part as NSString, sz = t.size(withAttributes: at)
                    t.draw(at: CGPoint(x: x, y: y), withAttributes: at)
                    let trimmed = part.trimmingCharacters(in: .whitespaces)
                    let lead = (String(part.prefix { $0 == " " }) as NSString).size(withAttributes: at).width
                    // Ink height only, not the full line box.
                    let r = CGRect(x: x + lead, y: CGFloat(h) - y - sz.height + size * 0.28, width: (trimmed as NSString).size(withAttributes: at).width, height: size * 0.78)
                    if !trimmed.isEmpty { if k % 2 == 1 { out.secret.append((trimmed, r)) } else { out.plain.append((trimmed, r)) } }
                    x += sz.width
                }
            }
        }
        out.image = c.makeImage()!
        return out
    }
    /// Share of `r` covered by the hits, sampled along its middle and edges.
    static func covered(_ r: CGRect, _ hits: [Privacy.Hit], _ i: CGImage) -> Double {
        let rects = hits.map { CGRect(x: $0.rect.minX * CGFloat(i.width), y: $0.rect.minY * CGFloat(i.height), width: $0.rect.width * CGFloat(i.width), height: $0.rect.height * CGFloat(i.height)) }
        var n = 0, k = 0
        for x in stride(from: r.minX + 2, through: r.maxX - 2, by: 3) { for y in [r.minY + 3, r.midY, r.maxY - 3] { n += 1; if rects.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { k += 1 } } }
        return Double(k) / Double(max(n, 1))
    }
}

final class PrivacyBench: XCTestCase {
    func testAccuracy() throws {
        Recognizer.prepare()
        var found = 0, secrets = 0, wrong = 0, plain = 0, time = 0.0
        for s in Bench.screens.map(Bench.make) {
            let t = Date(), hits = try Privacy.scan(s.image); time += Date().timeIntervalSince(t)
            for (text, r) in s.secret { secrets += 1; let c = Bench.covered(r, hits, s.image); if c >= 0.97 { found += 1 } else { print("BENCH missed \(Int(c * 100))% \(s.name): \(text)") } }
            for (text, r) in s.plain { plain += 1; let c = Bench.covered(r, hits, s.image); if c > 0.12 { wrong += 1; print("BENCH overblurred \(Int(c * 100))% \(s.name): \(text)") } }
        }
        print("BENCH hidden \(found)/\(secrets), wrongly blurred \(wrong)/\(plain), \(Int(time / 6 * 1000)) ms per screen")
    }
    /// Full Retina screen packed with text: the slowest thing a screenshot can be.
    func testDenseScreenSpeed() throws {
        let line = "Lorem ipsum dolor sit amet Hannah Reimers consectetur 88213377 adipiscing elit sed do eiusmod tempor incididunt ut labore"
        let i = PrivacyTests.page(photo: nil, size: (3024, 1964), font: 26, step: 40, lines: (0..<44).map { "\($0) \(line) \(line)" })
        _ = try Privacy.scan(i)
        var t = Date(); let h = try Privacy.scan(i); print("BENCH dense 3024x1964: \(Int(Date().timeIntervalSince(t) * 1000)) ms, \(h.count) hits of 176")
        let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false
        t = Date(); try VNImageRequestHandler(cgImage: i).perform([r]); print("BENCH dense, one request: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        t = Date(); let g = Scanner.Gray(i); let g1 = Date(); _ = Privacy.media(i); print("BENCH gray \(Int(g1.timeIntervalSince(t) * 1000)) ms, media \(Int(Date().timeIntervalSince(g1) * 1000)) ms, \(g.w)")
        t = Date(); let o = Privacy.hide(h, in: i)!; print("BENCH hide \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        t = Date(); let d = NSMutableData(), w = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil)!; CGImageDestinationAddImage(w, o, nil); CGImageDestinationFinalize(w); print("BENCH png \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    }

    func testStages() throws {
        func ms(_ l: String, _ n: Int = 3, _ f: () throws -> Void) rethrows { try f(); let t = Date(); for _ in 0..<n { try f() }; print("BENCH stage \(l): \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000 / Double(n))) ms") }
        Recognizer.prepare()
        let line = "Lorem ipsum dolor sit amet Hannah Reimers consectetur 88213377 adipiscing elit sed do eiusmod tempor incididunt ut labore"
        let dense = PrivacyTests.page(photo: nil, size: (3024, 1964), font: 26, step: 40, lines: (0..<44).map { "\($0) \(line) \(line)" }), crm = Bench.make(Bench.screens[1]).image
        for (n, i) in [("dense", dense), ("crm", crm)] {
            var obs: [VNRecognizedTextObservation] = []
            try ms("\(n) read whole") { let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false; try VNImageRequestHandler(cgImage: i).perform([r]); obs = r.results ?? [] }
            for k in [2, 3] { try ms("\(n) read in \(k) strips") { DispatchQueue.concurrentPerform(iterations: k) { j in let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false; r.regionOfInterest = CGRect(x: 0, y: Double(j) / Double(k), width: 1, height: 1 / Double(k)); try? VNImageRequestHandler(cgImage: i).perform([r]) } } }
            try ms("\(n) read a tenth") { let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false; r.regionOfInterest = CGRect(x: 0, y: 0.5, width: 1, height: 0.1); try VNImageRequestHandler(cgImage: i).perform([r]) }
            let text = obs.compactMap { $0.topCandidates(1).first }
            ms("\(n) find in \(text.count) lines (names known)") { for t in text { _ = Privacy.find(in: t.string) } }
            ms("\(n) names only") { for t in text { _ = Names.find(in: t.string) } }
            ms("\(n) boxes") { for t in text { for r in Privacy.find(in: t.string) { _ = try? t.boundingBox(for: r) } } }
            try ms("\(n) faces") { try VNImageRequestHandler(cgImage: i).perform([VNDetectFaceRectanglesRequest()]) }
            let c = CIContext(), ci = CIImage(cgImage: i), rects = text.prefix(40).map { t in CGRect(x: t.string.count % 7 == 0 ? 0.1 : 0.2, y: 0.2, width: 0.1, height: 0.02) }
            ms("\(n) hide 40, kept context") { _ = c.createCGImage(Privacy.hide(rects, in: ci), from: ci.extent) }
        }
    }

    /// The recording thread must stay free, whatever is on screen.
    func testLiveCheckNeverHoldsUpARecording() async throws {
        Recognizer.prepare()
        let line = "Lorem ipsum dolor sit amet Hannah Reimers consectetur 88213377 adipiscing elit sed do eiusmod tempor incididunt ut labore", ci = CIContext()
        let frames = (0..<30).map { n in PrivacyTests.buffer(PrivacyTests.page(photo: nil, dy: -CGFloat(n * 24), size: (3024, 1964), font: 26, step: 40, lines: (0..<66).map { "\($0) \(line) \(line)" }), ci) }
        let live = LiveCheck(), t0 = CACurrentMediaTime()
        nonisolated(unsafe) var shown = 0
        live.onPreview = { _, _ in shown += 1 }
        var worst = 0.0, total = 0.0
        for i in 0..<180 {
            let wait = t0 + Double(i) / 30 - CACurrentMediaTime(); if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let k = i % 58, t = CACurrentMediaTime(); live.add(frames[k < 30 ? k : 58 - k], at: Double(i) / 30)
            let d = CACurrentMediaTime() - t; worst = max(worst, d); total += d
        }
        let t = CACurrentMediaTime(), m = await live.finish(duration: 6), left = CACurrentMediaTime() - t
        print("BENCH live stress, 6 s of dense 3024x1964 scrolling: per frame \(String(format: "%.1f", total / 180 * 1000)) ms, worst \(String(format: "%.1f", worst * 1000)) ms, \(live.readCount) reads, \(shown) previews, left after stopping \(Int(left * 1000)) ms, \(m?.count ?? -1) masks")
        XCTAssertNotNil(m); XCTAssertLessThan(worst, 0.033, "a frame could be dropped"); XCTAssertLessThan(left, 1.5)
    }
}
