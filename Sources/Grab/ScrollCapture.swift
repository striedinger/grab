import AppKit
import ScreenCaptureKit
import GrabCore
import SwiftUI

final class ScrollModel: ObservableObject {
    /// How many screenfuls there are so far.
    @Published var screens = 1.0
    @Published var lost = false
    @Published var full = false
    var onDone: () -> Void = {}, onCancel: () -> Void = {}
}

struct ScrollHUD: View {
    @ObservedObject var m: ScrollModel
    private var words: (String, String) {
        if m.full { return ("checkmark.circle", "That's as long as it can get") }
        if m.lost { return ("exclamationmark.arrow.circlepath", "Too fast. Scroll back a little") }
        return m.screens < 1.02 ? ("arrow.down", "Scroll down slowly") : ("arrow.down", String(format: "%.1f screens", m.screens))
    }
    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Label(words.1, systemImage: words.0).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(m.lost ? Color.white : .primary).contentTransition(.numericText())
                    .padding(.horizontal, 18).frame(height: Chip.height)
                    .background { if m.lost { Capsule().fill(.orange) } }
                    .glassEffect(.regular, in: .capsule)
                Button { m.onCancel() } label: { Text("Cancel").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 18).frame(height: Chip.height).contentShape(Capsule()) }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule).help("Esc")
                Button { m.onDone() } label: {
                    Text("Done").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 22).frame(height: Chip.height).background(Color.accentColor, in: .capsule).contentShape(Capsule())
                }.buttonStyle(.plain).help("Return")
            }.padding(20).animation(.snappy(duration: 0.2), value: m.lost)
        }
    }
}

/// Watches an area or window while you scroll it and makes one tall picture of it.
final class ScrollCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let target: Target, model = ScrollModel()
    private let queue = DispatchQueue(label: "scrolling", qos: .userInteractive), stitcher = Stitcher()
    private var stream: SCStream?, outline: RecordingFrame?, panel: OverlayPanel?
    private var seen = false, changed = 0.0, done = false   // queue
    #if DEBUG
    private var came = 0.0, gap = 0.0, work = 0.0
    /// The longest wait for a frame and the longest time spent on one, in ms.
    var pace: String { queue.sync { "longest wait \(Int(gap * 1000)) ms, slowest frame \(Int(work * 1000)) ms" } }
    #endif
    var onFailure: (Error) -> Void = { _ in }
    init(_ t: Target) { target = t }

    @MainActor func start() async throws {
        let (filter, c) = try await Capturer.filter(for: target)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60); c.pixelFormat = kCVPixelFormatType_32BGRA
        c.showsCursor = false; c.queueDepth = 8
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = s
        try await s.startCapture()
        let t = CACurrentMediaTime()
        while !queue.sync(execute: { seen }) {
            guard CACurrentMediaTime() - t < 10 else { throw MovieError("macOS didn't start the capture. Please try again.") }
            try await Task.sleep(for: .milliseconds(10))
        }
        let f = target.frame, mid = CGPoint(x: f.midX, y: f.midY)
        let screen = NSScreen.screens.first { Geometry.flip($0.frame, primaryHeight: Capturer.primaryHeight).contains(mid) } ?? NSScreen.screens[0]
        outline = RecordingFrame(around: f, display: screen.displayID, color: .controlAccentColor)
        let p = OverlayPanel(frame: RecordingHUD.place(CGSize(width: 520, height: 84), near: f), level: .statusBar)
        p.acceptsKey = false; p.isMovableByWindowBackground = true
        let host = ClickThroughHost(rootView: ScrollHUD(m: model)); host.sizingOptions = []
        p.contentView = host; p.orderFrontRegardless(); panel = p
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !done, type == .screen, let b = sb.imageBuffer,
              ((CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first?[.status] as? Int) == SCFrameStatus.complete.rawValue else { return }
        #if DEBUG
        let t0 = CACurrentMediaTime(); if seen { gap = max(gap, t0 - came) }; came = t0
        defer { work = max(work, CACurrentMediaTime() - t0) }
        #endif
        let step = stitcher.add(b)
        seen = true; changed = CACurrentMediaTime(); if step == .full { done = true }
        let n = Double(stitcher.height) / Double(max(1, stitcher.frameHeight))
        DispatchQueue.main.async { [model] in
            if step != .still || model.lost { model.lost = step == .lost }
            if abs(n - model.screens) > 0.04 { model.screens = n }
            if step == .full { model.full = true }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { DispatchQueue.main.async { if self.stream != nil { self.onFailure(error) } } }

    @MainActor func finish() async throws -> CGImage {
        panel?.close(); panel = nil; outline?.close(); outline = nil
        // Let the page settle and its scroll bar fade.
        let t = CACurrentMediaTime()
        while CACurrentMediaTime() - t < 0.8, CACurrentMediaTime() - queue.sync(execute: { changed }) < 0.3 { try? await Task.sleep(for: .milliseconds(30)) }
        stop()
        guard let i = await withCheckedContinuation({ c in queue.async { self.done = true; c.resume(returning: self.stitcher.image()) } }) else { throw MovieError("Nothing was captured.") }
        return i
    }
    @MainActor func stop() {
        panel?.close(); panel = nil; outline?.close(); outline = nil
        guard let s = stream else { return }
        stream = nil
        Task { try? await s.stopCapture(); _ = self }
    }
}
