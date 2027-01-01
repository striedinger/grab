import AVFoundation
import GrabCore
import SwiftUI
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif

/// Records the whole screen, across apps. iOS asks each time what to record, and whether with the microphone.
@MainActor final class Recorder: NSObject, ObservableObject {
    static let shared = Recorder()
    @Published private(set) var since: Date?
    @Published private(set) var saving = false

    #if canImport(ScreenCaptureKit)
    private var stream: SCStream?, tape: Tape?, id = UUID(), asked = false

    func start() {
        guard since == nil, !saving, !asked else { return }
        let p = SCContentSharingPicker.shared
        guard p.isAvailable else { Store.shared.trouble = "Screen recording isn't allowed on this iPhone."; return }
        var c = SCContentSharingPickerConfiguration(); c.showsMicrophoneControl = true
        p.defaultConfiguration = c
        p.add(self); p.isActive = true; asked = true
        p.present()
    }
    private func begin(_ f: SCContentFilter) async {
        asked = false
        guard stream == nil else { return }
        id = UUID()
        let k = CGFloat(f.pointPixelScale), w = Int(f.contentRect.width * k) & ~1, h = Int(f.contentRect.height * k) & ~1
        do {
            guard w > 0, h > 0 else { throw MovieError("iOS didn't say what to record.") }
            let c = SCStreamConfiguration()
            c.width = w; c.height = h   // iOS decides on the pace and pixel format, up to 60 frames a second
            c.capturesAudio = true; c.sampleRate = 48_000; c.channelCount = 2; c.excludesCurrentProcessAudio = true
            let t = Tape(try MovieWriter(url: Store.shared.library.masterURL(id), width: w, height: h, h264: false, fps: 60, systemAudio: true, mic: f.isMicrophoneEnabled), mic: f.isMicrophoneEnabled)
            let s = SCStream(filter: f, configuration: c, delegate: self)
            try s.addStreamOutput(t, type: .screen, sampleHandlerQueue: t.queue)
            try s.addStreamOutput(t, type: .audio, sampleHandlerQueue: t.queue)
            if f.isMicrophoneEnabled { try s.addStreamOutput(t, type: .microphone, sampleHandlerQueue: t.queue) }
            stream = s; tape = t
            // Noted first, so a recording that is cut short can be found again.
            var r = Recording(id: id, duration: 0, hasMic: f.isMicrophoneEnabled, hasSystemAudio: true)
            r.isUnfinished = true; r.startedAt = Date()
            try Store.shared.library.begin(r)
            try await s.startCapture()
            since = Date()
        } catch { stream = nil; tape?.cancel(); tape = nil; since = nil; Store.shared.library.drop(id); Store.shared.trouble = "Couldn't start recording. \(error.localizedDescription)" }
    }
    func stop() async {
        guard let s = stream else { return }
        stream = nil
        try? await s.stopCapture()
        await finish()
    }
    /// Also when recording was stopped from the status bar, with the app in the background.
    private func finish() async {
        guard let t = tape else { return }
        tape = nil; since = nil; saving = true
        let work = UIApplication.shared.beginBackgroundTask(withName: "Save recording")
        defer { saving = false; UIApplication.shared.endBackgroundTask(work) }
        do {
            let d = try await t.finish()
            var r = Recording(id: id, duration: d, hasMic: t.heard, hasSystemAudio: true)
            r.startedAt = t.startedAt
            try await Store.shared.add(recording: r, open: true)
        } catch { Store.shared.trouble = "Couldn't save the recording. \(error.localizedDescription)" }
    }
    #else
    func start() { Store.shared.trouble = "The iOS Simulator can't record its screen. Use an iPhone." }
    func stop() async {}
    #endif
}

#if canImport(ScreenCaptureKit)
extension Recorder: SCContentSharingPickerObserver, SCStreamDelegate {
    nonisolated func contentSharingPicker(_ p: SCContentSharingPicker, didCancelFor stream: SCStream?) { Task { @MainActor in self.asked = false } }
    nonisolated func contentSharingPicker(_ p: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        nonisolated(unsafe) let f = filter
        Task { @MainActor in await self.begin(f) }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in self.asked = false; Store.shared.trouble = "Couldn't start recording. \(error.localizedDescription)" }
    }
    nonisolated func stream(_ s: SCStream, didStopWithError error: any Error) {
        log.info("stream stopped: \(error)")
        Task { @MainActor in guard self.stream === s else { return }; self.stream = nil; await self.finish() }
    }
}

/// Takes what is captured to the file, all on one queue.
private final class Tape: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "record", qos: .userInteractive), mic: Bool
    private let writer: MovieWriter
    init(_ w: MovieWriter, mic: Bool) { writer = w; self.mic = mic }
    /// Whether anything came from the microphone.
    var heard: Bool { queue.sync { writer.micSamples > 0 } }
    var startedAt: Date? { queue.sync { writer.startedAt } }
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            guard let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]], let n = a.first?[.status] as? Int, SCFrameStatus(rawValue: n) == .complete else { return }
            writer.append(sb, to: .video)
        case .audio: writer.append(sb, to: .system)
        case .microphone: writer.append(sb, to: .mic)
        @unknown default: break
        }
    }
    func finish() async throws -> Double {
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        queue.sync {}   // what was already on its way
        return try await writer.finish(at: end)
    }
    func cancel() { queue.sync { writer.cancel() } }
}
#endif
