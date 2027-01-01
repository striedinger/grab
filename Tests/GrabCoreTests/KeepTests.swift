import AVFoundation
import CoreImage
import XCTest
@testable import GrabCore

/// Nothing gets lost, comes back or goes out by accident.
final class KeepTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func library() throws -> Library { try Library(folder: dir.appendingPathComponent("f"), support: dir.appendingPathComponent("s")) }
    private func tmp(_ s: String) throws -> URL { let u = dir.appendingPathComponent(UUID().uuidString); try Data(s.utf8).write(to: u); return u }
    private func text(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "nothing" }

    @MainActor func testEditsAreWrittenOnceAndReadAtOnce() async throws {
        let l = try library()
        var r = Recording(duration: 9, hasMic: false, hasSystemAudio: false)
        try l.save(r)
        for i in 1...50 { r.trim = Span(Double(i) / 10, 9); l.saveSoon(r) { XCTFail("\($0)") } }
        XCTAssertEqual(l.recording(r.id)?.trim.start, 5)                      // what was meant, though not written yet
        XCTAssertEqual(try library().recording(r.id)?.trim.start, 0)
        l.flush(); XCTAssertEqual(try library().recording(r.id)?.trim.start, 5)
        r.trim.start = 6; l.saveSoon(r) { XCTFail("\($0)") }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(try library().recording(r.id)?.trim.start, 6)
        // A direct save isn't overwritten by an older edit that was still waiting.
        r.trim.start = 7; l.saveSoon(r) { XCTFail("\($0)") }; r.trim.start = 8; try l.save(r); l.flush()
        XCTAssertEqual(try library().recording(r.id)?.trim.start, 8)
    }
    @MainActor func testFinishedFilesFollowTheirCapture() throws {
        let l = try library(), c = Capture(kind: .video, fileName: "a.mp4")
        var renamed: [String] = []
        l.onRename = { renamed = [$0.lastPathComponent, $1.lastPathComponent] }
        l.add(c); l.markStale(c.id, true); XCTAssertTrue(try library().stale.contains(c.id))
        try l.put(tmp("one"), for: c.id)
        l.rename(c.id, to: "b"); XCTAssertEqual(renamed, ["a.mp4", "b.mp4"])
        try l.put(tmp("two"), for: c.id)
        XCTAssertEqual(text(l.folder.appendingPathComponent("b.mp4")), "two")
        XCTAssertFalse(FileManager.default.fileExists(atPath: l.folder.appendingPathComponent("a.mp4").path))
    }
    @MainActor func testDeletedStaysDeleted() async throws {
        let l = try library(), id = UUID()
        var r = try await Fake.movie(l.masterURL(id), seconds: 1, mic: false, system: false), gone: UUID?
        r.id = id; r.hasWatermark = true; try l.save(r)
        let c = Capture(id: id, kind: .video, fileName: "a.mp4"); l.add(c); l.onTrash = { gone = $0 }
        l.saveSoon(r) { XCTFail("\($0)") }
        do {
            try await Exporter.export(master: l.masterURL(id), recording: r, to: l.url(c), h264: false, mark: Watermark(text: "x", logo: nil), place: { XCTAssertNil(l.trash(id)); try l.put($0, for: id) })
            XCTFail("put back a deleted file")
        } catch is CancellationError {}
        XCTAssertEqual(gone, id); l.flush(); try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: dir.path).filter { $0.contains(id.uuidString) || $0.hasSuffix("mp4") || $0.contains("/.") }, [])
    }
    @MainActor func testFailedDeletionChangesNothing() throws {
        let l = try library(), c = Capture(kind: .image, fileName: "a.png")
        try Data([1]).write(to: l.url(c)); l.add(c); try Data([2]).write(to: l.masterURL(c.id))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: l.url(c).path); defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: l.url(c).path) }
        XCTAssertNotNil(l.trash(c.id)); XCTAssertNotNil(l.item(c.id)); XCTAssertTrue(FileManager.default.fileExists(atPath: l.masterURL(c.id).path))
    }

    /// The file as it is on disk in the middle of a recording, as after a crash.
    @MainActor func testCutShortRecordingsComeBack() async throws {
        for h264 in [false, true] {
            let l = try Library(folder: dir.appendingPathComponent("f\(h264)"), support: dir.appendingPathComponent("s\(h264)")), id = UUID(), live = dir.appendingPathComponent("live\(h264).mp4")
            let w = try MovieWriter(url: live, width: 640, height: 360, h264: h264, fps: 30, systemAudio: true, mic: true), base = CMTime(seconds: 1000, preferredTimescale: 48_000)
            for i in 0..<600 {
                let at = base + CMTime(value: CMTimeValue(i), timescale: 30)
                w.append(Fake.frame(640, 360, gray: UInt8(40 + i % 100), at: at), to: .video)
                if i % 3 == 0 { w.append(Fake.tone(440, channels: 1, at: at), to: .mic); w.append(Fake.tone(880, channels: 2, at: at), to: .system) }
                try await Task.sleep(for: .milliseconds(3))
            }
            try await Task.sleep(for: .milliseconds(300))
            try FileManager.default.copyItem(at: live, to: l.masterURL(id))
            var r = Recording(id: id, duration: 0, hasMic: true, hasSystemAudio: true); r.isUnfinished = true; r.isPrivate = true; try l.save(r)
            var other = Recording(duration: 3, hasMic: false, hasSystemAudio: false); try l.save(other); other.isPrivate = true   // finished, but not this one's business
            l.live = [id]; let early = await l.bringBack(); XCTAssertTrue(early.isEmpty); l.live = []   // one that is still running
            let back = await l.bringBack(); w.cancel()
            XCTAssertEqual(back.map(\.id), [id]); XCTAssertEqual(l.items.map(\.id), [id]); XCTAssertTrue(l.stale.contains(id))
            guard var b = back.first else { return }
            print("BENCH cut short at 20 s, h264 \(h264): \(b.duration) s came back")
            XCTAssertGreaterThan(b.duration, 9); XCTAssertTrue(b.isPrivate); XCTAssertFalse(b.isUnfinished)
            b.masks = []; b.hasWatermark = true; let out = dir.appendingPathComponent("out\(h264).mp4")
            try await Exporter.export(master: l.masterURL(id), recording: b, to: out, h264: h264, mark: Watermark(text: "x", logo: nil))
            let d = try await AVURLAsset(url: out).load(.duration).seconds; XCTAssertEqual(d, b.duration, accuracy: 0.2)
            let again = await l.bringBack(); XCTAssertTrue(again.isEmpty)
        }
    }
    func testWhatMakesADifferentVideo() {
        var a = Recording(duration: 9, hasMic: true, hasSystemAudio: false), b = a
        b.writeUp = "x"; b.words = [Word(id: 0, text: "hi", start: 0, end: 1)]; b.masks = []; XCTAssertTrue(a.looksLike(b))
        b.showCaptions = true; XCTAssertFalse(a.looksLike(b)); b = a
        b.isPrivate = true; XCTAssertFalse(a.looksLike(b)); a.isPrivate = true; XCTAssertTrue(a.looksLike(b)); a.masks = []; XCTAssertFalse(a.looksLike(b))
    }

    // MARK: Hiding

    func testMaskIndexMissesNothing() {
        var g = SystemRandomNumberGenerator()
        let all = (0..<3000).map { _ in let s = Double.random(in: -1...300, using: &g); return Privacy.Mask(rect: CGRect(x: 0, y: 0, width: 0.1, height: 0.1), start: s, end: s + (Bool.random() ? Double.random(in: 0...0.2) : Double.random(in: 0...80))) } + [Privacy.Mask(rect: .zero, start: 5, end: 5)]
        let x = MaskIndex.of(all)
        for t in (0..<4000).map({ Double($0) / 10 - 5 }) + all.prefix(500).flatMap({ [$0.start, $0.end] }) { XCTAssertEqual(x.at(t).sorted(), all.indices.filter { t >= all[$0].start && t < all[$0].end }, "\(t)") }
        XCTAssertTrue(MaskIndex.of([]).at(1).isEmpty); XCTAssertTrue(MaskIndex.of(all) === MaskIndex.of(all))
    }
    func testWithoutMemoryItIsCoveredPlainly() throws {
        let size = CGSize(width: 200, height: 100), red = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        let c = Privacy.covers([CGRect(x: 0.5, y: 0, width: 0.2, height: 0.4)], size).map { Privacy.Cover(cell: $0.cell, at: $0.at, mask: nil, areas: $0.areas) }
        let i = try XCTUnwrap(CIContext().createCGImage(Privacy.hide(c, in: red), from: red.extent)), at = { (x: Int, y: Int) in NSBitmapImageRep(cgImage: i).colorAt(x: x, y: y)! }
        XCTAssertLessThan(at(120, 20).redComponent - at(120, 20).greenComponent, 0.1); XCTAssertGreaterThan(at(20, 20).redComponent, 0.9); XCTAssertLessThan(at(20, 20).greenComponent, 0.3); XCTAssertLessThan(at(120, 80).greenComponent, 0.3)
    }

    // MARK: The iPhone finds the Mac

    @MainActor func testQuickChangesKeepTheName() async throws {
        let mac = UUID().uuidString, r = Handover.Receiver(mac: mac, folder: dir.appendingPathComponent("in")), a = Handover.Peer(mac: mac, name: "Mac"), code = Handover.Peer(mac: mac, name: "Mac")
        r.allow([a]); for _ in 0..<100 where !r.isReady { try await Task.sleep(for: .milliseconds(50)) }
        for _ in 0..<4 { r.allow([a], pending: code); r.allow([a]) }
        r.allow([a], pending: code)
        for _ in 0..<100 where !r.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(r.isReady)
        try await Handover.hello(code, device: "Phone")
        r.allow([])
    }
}
