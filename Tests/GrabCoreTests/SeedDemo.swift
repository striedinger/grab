import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import GrabCore

/// Fills a throwaway library: SEED_DIR=/some/dir, then run the app with GRAB_HOME set to it.
final class SeedDemo: XCTestCase {
    func testSeed() async throws {
        guard let p = ProcessInfo.processInfo.environment["SEED_DIR"] else { throw XCTSkip("SEED_DIR not set") }
        let d = URL(fileURLWithPath: p)
        let l = try Library(folder: d.appendingPathComponent("files"), support: d.appendingPathComponent("support"))
        var a = Capture(kind: .image, fileName: "Billing settings.png"); a.text = "Billing settings ana@example.com"; a.summary = "Billing contact and plan."
        let w = CGImageDestinationCreateWithURL(l.url(a) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(w, PrivacyTests.page(photo: CGRect(x: 900, y: 120, width: 560, height: 400), lines: ["Billing settings", "Owner: Maria Gonzalez", "Contact ana@example.com today", "Plan: Team", "Card 4242 4242 4242 4242", "Total $12,450.00"]), nil)
        XCTAssertTrue(CGImageDestinationFinalize(w)); l.add(a)

        let id = UUID()
        var r = try await Fake.movie(l.masterURL(id), seconds: 8, size: (1280, 720), mic: true, system: false)
        r.id = id
        r.strokes = [Stroke(kind: .box, points: [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.6, y: 0.6)], times: [0, 0.4])]
        r.clicks = [Click(point: CGPoint(x: 0.7, y: 0.3), time: 4)]
        r.words = "So um here is the billing page. Click export to download it.".split(separator: " ").enumerated().map { i, s in
            let t = 0.3 + Double(i) * 0.4 + (i > 6 ? 2 : 0); return Word(id: i, text: String(s), start: t, end: t + 0.35) }
        try l.save(r)
        var v = Capture(id: id, kind: .video, fileName: "Billing page walkthrough.mp4"); v.text = "billing page export"
        try await Exporter.export(master: l.masterURL(id), recording: r, to: l.url(v), h264: false); l.add(v); l.flush()
    }
}
