import XCTest
@testable import GrabCore

final class HandoverTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @MainActor private func ready(_ r: Handover.Receiver) async throws {
        for _ in 0..<100 where !r.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(r.isReady, "the Mac never became visible")
    }
    private func file(_ n: String, _ size: Int) throws -> (URL, Data) {
        let d = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ ($0 >> 8)) }), u = dir.appendingPathComponent(n)
        try d.write(to: u); return (u, d)
    }
    private func fails(_ words: String, _ f: () async throws -> Void) async {
        do { try await f(); XCTFail("should have failed: \(words)") } catch { XCTAssertTrue(error.localizedDescription.contains(words), error.localizedDescription) }
    }

    func testLink() {
        let p = Handover.Peer(mac: UUID().uuidString, name: "Ana's Mac & more")
        XCTAssertEqual(Handover.Peer(link: p.link), p)
        for bad in ["grab-app://connect?m=x&i=y&k=z&n=q", "https://connect?m=\(p.mac)", p.link.absoluteString.replacingOccurrences(of: "k=", with: "k=AAAA"), "file:///tmp/a.png"] { XCTAssertNil(Handover.Peer(link: URL(string: bad)!), bad) }
    }
    func testNames() {
        XCTAssertEqual(Library.safeName("../../etc/passwd"), "-..-etc-passwd")
        XCTAssertEqual(Library.safeName("Billing: May"), "Billing- May")
        XCTAssertFalse(Library.safeName("..").isEmpty)
    }

    @MainActor func testEverythingArrives() async throws {
        let mac = UUID().uuidString, r = Handover.Receiver(mac: mac, folder: dir.appendingPathComponent("in"))
        let code = Handover.Peer(mac: mac, name: "Mac")
        var hello: Handover.Peer?, got: [(Handover.Parcel, [Data])] = [], refuse = false
        r.onHello = { hello = $0 }
        r.onParcel = { p, f in if refuse { throw MovieError("No room") }; got.append((p, try f.map { try Data(contentsOf: $0) })) }
        r.allow([], pending: code); try await ready(r)

        // The code works once it is shown, and only for the one who has it.
        try await Handover.hello(Handover.Peer(link: code.link)!, device: "Phone")
        XCTAssertEqual(hello?.name, "Phone"); XCTAssertEqual(hello?.key, code.key)
        let phone = hello!, tablet = Handover.Peer(mac: mac, name: "Mac")
        r.allow([phone, tablet]); try await ready(r)
        await fails("no longer valid") { try await Handover.hello(phone, device: "Phone") }

        // A video with its edits, from the first and the second device.
        let (movie, bytes) = try file("m", 7_300_001)
        var rec = Recording(id: UUID(), duration: 3, hasMic: true, hasSystemAudio: false)
        rec.strokes = [Stroke(kind: .arrow, points: [.zero, CGPoint(x: 1, y: 1)], times: [0, 1])]; rec.trim = Span(0.5, 2)
        let c = Capture(id: rec.id, kind: .video, fileName: "Demo.mp4")
        for p in [phone, tablet] { try await Handover.send(.init(video: c, rec), files: [movie], to: p) }
        XCTAssertEqual(got.count, 2)
        for g in got { XCTAssertEqual(g.0.recording, rec); XCTAssertEqual(g.0.capture, c); XCTAssertEqual(g.1, [bytes]) }

        // A picture, finished and original.
        let (a, ad) = try file("a", 40_000), (b, bd) = try file("b", 1)
        var e = ImageEdits(); e.isPrivate = true; e.marks = [Annotation(tool: .box, points: [.zero, CGPoint(x: 9, y: 9)])]
        try await Handover.send(.init(picture: Capture(kind: .image, fileName: "P.png"), e), files: [a, b], to: phone)
        XCTAssertEqual(got.last?.0.edits, e); XCTAssertEqual(got.last?.1, [ad, bd])

        // What the Mac says is passed on, and nothing is left behind.
        refuse = true
        await fails("No room") { try await Handover.send(.init(video: c, rec), files: [movie], to: phone) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("in").path), [])

        // Removing one leaves the other.
        refuse = false; r.allow([tablet]); try await ready(r)
        let n = got.count
        await fails("didn't accept this device") { try await Handover.send(.init(video: c, rec), files: [movie], to: phone) }
        XCTAssertEqual(got.count, n)
        try await Handover.send(.init(video: c, rec), files: [movie], to: tablet); XCTAssertEqual(got.count, n + 1)
        r.allow([])
    }

    /// Someone on the same network who can see the Mac but has the wrong key.
    @MainActor func testStrangers() async throws {
        let mac = UUID().uuidString, r = Handover.Receiver(mac: mac, folder: dir.appendingPathComponent("in"))
        let good = Handover.Peer(mac: mac, name: "Mac"); var bad = good, came = 0
        bad.key[0] ^= 1
        r.onParcel = { _, _ in came += 1 }; r.onHello = { _ in came += 1 }
        r.allow([good]); try await ready(r)
        let (f, _) = try file("f", 1000), rec = Recording(id: UUID(), duration: 1, hasMic: false, hasSystemAudio: false), wrong = bad
        await fails("didn't accept this device") { try await Handover.send(.init(video: Capture(kind: .video, fileName: "x"), rec), files: [f], to: wrong) }
        XCTAssertEqual(came, 0)
        r.allow([])
        await fails("wasn't found") { try await Handover.hello(Handover.Peer(mac: UUID().uuidString, name: "Nobody"), device: "x") }
    }

    @MainActor func testSpeed() async throws {
        let mac = UUID().uuidString, r = Handover.Receiver(mac: mac, folder: dir.appendingPathComponent("in")), p = Handover.Peer(mac: mac, name: "Mac")
        r.allow([p]); try await ready(r)
        let u = dir.appendingPathComponent("big"); try Data(count: 300 << 20).write(to: u)
        let rec = Recording(id: UUID(), duration: 1, hasMic: false, hasSystemAudio: false), t = Date()
        try await Handover.send(.init(video: Capture(kind: .video, fileName: "x"), rec), files: [u], to: p)
        print("BENCH handover 300 MB on one Mac: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        r.allow([])
    }
}
