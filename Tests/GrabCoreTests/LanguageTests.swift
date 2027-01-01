import AppKit
import Translation
import XCTest
@testable import GrabCore

/// Translation, write-ups and search by meaning, with the real models on this Mac.
final class TranslateTests: XCTestCase {
    static func screen() -> CGImage {
        let c = CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
        c.setFillColor(CGColor(srgbRed: 0.1, green: 0.12, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 360, height: 1000))
        c.setFillColor(CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)); c.addPath(CGPath(roundedRect: CGRect(x: 440, y: 120, width: 330, height: 80), cornerWidth: 20, cornerHeight: 20, transform: nil)); c.fillPath()
        c.translateBy(x: 0, y: 1000); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        func t(_ s: String, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ k: NSColor, _ w: CGFloat = 1100) { (s as NSString).draw(with: CGRect(x: x, y: y, width: w, height: 400), options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: z), .foregroundColor: k]) }
        t("Billing settings", 440, 70, 54, .black)
        t("Your next payment is due at the end of the month. You can change your plan at any time, and we will adjust the price for the days that are left.", 440, 170, 30, .darkGray, 1000)
        for (i, s) in ["Overview", "Customers", "Invoices", "Reports", "Settings"].enumerated() { t(s, 50, 90 + CGFloat(i) * 70, 30, .white) }
        t("Delete account", 440, 500, 30, .systemRed); t("$1,240.50", 440, 420, 44, .black)
        t("Save changes", 500, 818, 32, .white)
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()!
    }
    func session(to l: String) async throws -> TranslationSession {
        let en = Locale.Language(identifier: "en"), to = Locale.Language(identifier: l), s = await LanguageAvailability().status(from: en, to: to)
        try XCTSkipUnless(s == .installed, "\(l) isn't downloaded")
        return TranslationSession(installedSource: en, target: to)
    }
    func testTranslatesAPictureInPlace() async throws {
        let i = Self.screen(), lines = try await TextScanner.scan(i), blocks = Translator.blocks(lines)
        XCTAssertTrue(blocks.contains { $0.lines.count >= 2 && $0.text.contains("next payment") && $0.text.contains("days that are left") }, "\(blocks.map(\.text))")
        XCTAssertEqual(blocks.filter { ["Overview", "Customers", "Invoices", "Reports", "Settings"].contains($0.text) }.count, 5, "a list isn't a paragraph")
        XCTAssertEqual(Translator.language(of: blocks.map(\.text))?.minimalIdentifier, "en")
        for l in ["es", "de"] {
            let s = try await session(to: l), t = Date(), texts = try await Translator.translate(blocks.map(\.text), with: s), a = Date().timeIntervalSince(t)
            let u = Date(), out = Translator.render(i, blocks, texts)!
            print("BENCH translate \(l): \(Int(a * 1000)) ms, drawing \(Int(Date().timeIntervalSince(u) * 1000)) ms \(texts.prefix(4))")
            XCTAssertEqual(out.width, i.width)
            if let d = ProcessInfo.processInfo.environment["PICTURES"] { try NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: d).appendingPathComponent("translated-\(l).png")) }
            let again = try await TextScanner.scan(out).map(\.text).joined(separator: " ")
            XCTAssertFalse(again.contains("Customers") || again.contains("next payment"), "\(l): \(again)"); XCTAssertTrue(again.contains("1,240.50"))
        }
    }
    func testTranslatedCaptions() async throws {
        var r = Recording(duration: 6, hasMic: true, hasSystemAudio: false)
        r.words = "Open the billing page and click export.".split(separator: " ").enumerated().map { Word(id: $0.0, text: String($0.1), start: Double($0.0) * 0.5, end: Double($0.0) * 0.5 + 0.4) }
        let said = r.spokenCaptions.map(\.text), t = try await Translator.translate(said, with: try await session(to: "es"))
        r.captionLanguage = "es"; r.translations = Dictionary(zip(said, t)) { a, _ in a }; r.showCaptions = true
        XCTAssertEqual(r.captions.map(\.text), t); XCTAssertEqual(r.captions.map(\.span), r.spokenCaptions.map(\.span)); print("CAPTIONS", t)
        r.deletedWords = [0]; XCTAssertEqual(r.captions.first?.text, r.spokenCaptions.first?.text, "a changed caption shows as spoken until it is translated")
        XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(r)).translations, r.translations)
    }
}
final class MeaningTests: XCTestCase {
    static let bug = "So um, I'm on the invoices page, and I select two invoices here, and then I click export. And you can see it just spins, uh, forever. Nothing downloads. It should give me a CSV file. If I select only one invoice it works fine."
    static let how = "Okay so to add a teammate, first open settings, then go to members, click invite, type their email, pick the editor role, and hit send. They'll get an email with a link that's valid for seven days."
    func testWriteUps() async throws {
        try XCTSkipUnless(Naming.modelAvailable, "language model not available")
        for (k, n) in [(WriteUp.Kind.bug, Self.bug), (.steps, Self.how), (.summary, Self.how), (.bug, Self.how), (.steps, "Primero abre los ajustes, luego entra en miembros, pulsa invitar y escribe el correo de tu compañero.")] {
            let t = Date(), s = try await WriteUp.make(k, from: n); print("WRITEUP \(k) \(Int(Date().timeIntervalSince(t) * 1000)) ms\n\(s)\n---"); XCTAssertGreaterThan(s.count, 30)
        }
        do { _ = try await WriteUp.make(.summary, from: "Um hello"); XCTFail() } catch {}
        XCTAssertEqual(WriteUp.layout("T", [("Steps", ["1. Open it", "- Close it"], true), ("Extra", [""], false)]), "T\n\nSteps:\n1. Open it\n2. Close it")
    }
    func testFindsByMeaning() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at: d) }
        let l = try Library(folder: d.appendingPathComponent("f"), support: d.appendingPathComponent("s"))
        for (n, g) in [("a", ["pricing page", "compare plans", "costs"]), ("b", ["terminal error", "npm error", "module missing"]), ("c", ["recipe", "cook pasta", "dinner idea"]), ("d", nil)] as [(String, [String]?)] { var c = Capture(kind: .image, fileName: "\(n).png"); c.labels = g; c.text = "x"; l.add(c) }
        XCTAssertEqual(l.related("that price list").first?.fileName, "a.png"); XCTAssertEqual(l.related("cooking").first?.fileName, "c.png"); XCTAssertEqual(l.related("console error").first?.fileName, "b.png")
        XCTAssertTrue(l.related("kangaroo skateboard").isEmpty); XCTAssertTrue(l.search("price list").isEmpty)
        let many = (0..<500).map { _ in ["analytics dashboard", "weekly users", "growth", "retention", "churn rate", "conversion", "metrics", "engagement"] }
        let t = Date(); for m in many { _ = Meaning.fit("growth numbers last week", m) }; print("BENCH meaning: \(Int(Date().timeIntervalSince(t) * 1000)) ms for 500 captures")
        try XCTSkipUnless(Naming.modelAvailable, "language model not available")
        let x = await Meaning.labels(for: "Acme plans. Starter $12 per seat monthly, Business $29 per seat. Compare features"); print("LABELS", x ?? [])
        XCTAssertGreaterThan(Meaning.fit("that pricing page", x ?? []), Meaning.enough)
    }
}
