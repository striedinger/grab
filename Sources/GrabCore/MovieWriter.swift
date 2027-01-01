import AVFoundation
import CoreImage
import VideoToolbox

public enum VideoSettings {
    static func quality(h264: Bool, camera: Bool) -> Double { camera ? 0.8 : h264 ? 0.6 : 0.68 }   // faces show compression long before text does
    static let keyFrames = 4
    /// The first encoder of an app takes a while to start; later ones don't.
    public static func warmUp() { _ = try? VideoEncoder(width: 640, height: 360, h264: false, fps: 30, camera: false) }
    public static func video(width: Int, height: Int, h264: Bool, fps: Int, camera: Bool = false) -> [String: Any] {
        // Constant quality rather than a bitrate: a still screen costs almost nothing.
        var c: [String: Any] = [
            kVTCompressionPropertyKey_Quality as String: quality(h264: h264, camera: camera),
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalDurationKey: keyFrames,
            // In order, so any stretch between key frames can later be copied on its own.
            kVTCompressionPropertyKey_AllowFrameReordering as String: false,
        ]
        // Nearly twice as fast, and at this quality it looks no worse.
        if !h264 { c[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String] = true }
        if h264 { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        #if !os(macOS)
        // Phones differ in what their encoder knows, and AVAssetWriter crashes on what it doesn't.
        if let known = supported(h264) {
            for k in [kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kVTCompressionPropertyKey_AllowFrameReordering, kVTCompressionPropertyKey_Quality] where !known.contains(k as String) { c[k as String] = nil }
            if c[kVTCompressionPropertyKey_Quality as String] == nil { c[AVVideoAverageBitRateKey] = max(2_000_000, width * height * fps / 12) }
        }
        #endif
        return [
            AVVideoCodecKey: h264 ? AVVideoCodecType.h264 : .hevc,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: c,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }
    #if !os(macOS)
    private static let hevcKeys = keys(kCMVideoCodecType_HEVC), h264Keys = keys(kCMVideoCodecType_H264)
    private static func supported(_ h264: Bool) -> Set<String>? { h264 ? h264Keys : hevcKeys }
    private static func keys(_ c: CMVideoCodecType) -> Set<String>? {
        var d: CFDictionary?
        guard VTCopySupportedPropertyDictionaryForEncoder(width: 1920, height: 1080, codecType: c, encoderSpecification: nil, encoderIDOut: nil, supportedPropertiesOut: &d) == noErr, let d = d as? [String: Any] else { return nil }
        return Set(d.keys)
    }
    #endif
    static let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
    public static func audio(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000]
    }
}

public struct MovieError: LocalizedError {
    public var errorDescription: String?
    public init(_ s: String) { errorDescription = s }
}

/// Writes live samples to disk. Call everything from one serial queue.
public final class MovieWriter: @unchecked Sendable {
    public enum Track { case video, system, mic }
    /// What the finished video gets from the first frame on; keys and marks follow as they happen.
    public struct Dressing { public var mark: Watermark?, stamp: Stamp?
        public init(mark: Watermark? = nil, stamp: Stamp? = nil) { self.mark = mark; self.stamp = stamp } }
    public let url: URL
    /// Host time of the first frame: zero on the recording's timeline.
    public private(set) var origin: CMTime?
    public private(set) var startedAt: Date?
    public private(set) var micSamples = 0, systemSamples = 0
    /// The finished picture, made on the way. Set by `finish`; whoever uses it removes it.
    public private(set) var finished: URL?
    private let writer: AVAssetWriter, encoder: VideoEncoder, track: EncodedTrack
    private var system: AVAssetWriterInput?, mic: AVAssetWriterInput?
    private var lastVideo = CMTime.invalid, lastFrame: CVPixelBuffer?, repeated = false, count = 0
    private let width: Int, height: Int, h264: Bool, fps: Int, camera: Bool, dressing: Dressing?
    private var live: LivePicture?

    public init(url: URL, width: Int, height: Int, h264: Bool, fps: Int, systemAudio: Bool, mic wantsMic: Bool, camera: Bool = false, dressing: Dressing? = nil) throws {
        self.url = url; self.width = width; self.height = height; self.h264 = h264; self.fps = fps; self.camera = camera; self.dressing = dressing
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // Readable up to here even if the app or the computer stops before the end.
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)
        encoder = try VideoEncoder(width: width, height: height, h264: h264, fps: fps, camera: camera)
        track = EncodedTrack(encoder.format)
        writer.add(track.input)
        func audio(_ ch: Int) -> AVAssetWriterInput {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio(channels: ch))
            i.expectsMediaDataInRealTime = true
            writer.add(i)
            return i
        }
        // The microphone is always the first audio track; the exporter relies on it.
        if wantsMic { mic = audio(1) }
        if systemAudio { system = audio(2) }
        guard writer.startWriting() else { throw writer.error ?? MovieError("Could not start writing the recording.") }
    }

    public var error: Error? { writer.status == .failed ? writer.error ?? MovieError("Writing the recording failed.") : nil }

    public func append(_ sb: CMSampleBuffer, to track: Track) {
        guard writer.status == .writing, CMSampleBufferDataIsReady(sb) else { return }
        let pts = sb.presentationTimeStamp
        if track == .video { if let b = sb.imageBuffer { frame(b, at: pts, again: false) }; return }
        guard let origin, pts >= origin, let input = track == .mic ? mic : system, input.isReadyForMoreMediaData else { return }
        if input.append(sb) { if track == .mic { micSamples += 1 } else { systemSamples += 1 } }
    }
    private func frame(_ b: CVPixelBuffer, at time: CMTime, again: Bool) {
        var pts = time
        if origin == nil {
            writer.startSession(atSourceTime: pts); origin = pts
            startedAt = Date(timeIntervalSinceNow: pts.seconds - CMClockGetTime(CMClockGetHostTimeClock()).seconds)
            if let d = dressing {
                var r = Recording(duration: 1e7, hasMic: false, hasSystemAudio: false)
                r.startedAt = startedAt; r.hasWatermark = d.mark != nil; r.hasStamp = d.stamp != nil
                let new = { [width, height, h264, fps, camera] in try VideoEncoder(width: width, height: height, h264: h264, fps: fps, camera: camera) }
                live = try? LivePicture(r, mark: d.mark, stamp: d.stamp, zero: pts, width: width, height: height, format: encoder.format, make: new)
            }
        }
        // A frame repeated for an overlay may be stamped just after one that was still on its way.
        if repeated, lastVideo.isValid, pts <= lastVideo, (lastVideo - pts).seconds < 0.25 { pts = lastVideo + CMTime(value: 1, timescale: 600) }
        guard !lastVideo.isValid || pts > lastVideo, encoder.pending < 6 else { return }
        let n = count, turns = live?.turns(at: pts) ?? false
        count += 1; lastVideo = pts; lastFrame = b; repeated = again
        let clean = live?.add(b, n, at: pts) ?? false
        encoder.encode(b, at: pts, key: n == 0 || turns) { [track, live] s in track.put(n, s); if clean { live?.keep(n, s) } }
    }
    /// The marks and shortcuts on screen now, in host time.
    public func show(strokes: [Stroke], keys: [KeyPress]) { live?.show(strokes: strokes, keys: keys) }
    /// What was shown isn't what the finished video should have, so it is made afterwards.
    public func dropFinished() { live?.fail() }
    /// Call often: adds a frame when an overlay changes while the screen is still.
    public func tick(at now: CMTime) {
        guard let live, let b = lastFrame, writer.status == .writing, (now - lastVideo).seconds > 0.08 || repeated && (now - lastVideo).seconds >= 0.95 / Double(fps), live.changes(from: lastVideo, to: now) else { return }
        frame(b, at: now, again: true)
    }
    private static let small = CIContext(options: [.cacheIntermediates: false])
    /// The newest frame, small.
    public func still(_ side: CGFloat) -> CGImage? {
        guard let b = lastFrame else { return nil }
        let i = CIImage(cvPixelBuffer: b), k = min(1, side / max(i.extent.width, i.extent.height)), s = i.transformed(by: CGAffineTransform(scaleX: k, y: k))
        return Self.small.createCGImage(s, from: s.extent.integral)
    }

    /// `end` is host time. The last frame is held until then, because no new frames
    /// arrive while the screen is still.
    public func finish(at end: CMTime) async throws -> Double {
        if let e = error { live?.cancel(); writer.cancelWriting(); throw e }
        guard let origin, lastVideo.isValid else { live?.cancel(); writer.cancelWriting(); throw MovieError("Nothing was recorded.") }
        let stop = CMTimeMaximum(end, lastVideo + CMTime(value: 1, timescale: 30))
        // Repeat the last frame just before the end; ending the session alone does not stretch it.
        let tail = stop - CMTime(value: 1, timescale: 60)
        if tail > lastVideo, let b = lastFrame {
            for _ in 0..<200 where encoder.pending >= 6 { try? await Task.sleep(for: .milliseconds(5)) }
            frame(b, at: tail, again: true)
        }
        lastFrame = nil
        nonisolated(unsafe) let me = self
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { me.encoder.complete(); c.resume() } }
        async let picture = me.live?.finish(at: stop)
        [system, mic].forEach { $0?.markAsFinished() }
        await track.end(writer)
        writer.endSession(atSourceTime: stop)
        await writer.finishWriting()
        finished = await picture
        guard writer.status == .completed else { throw writer.error ?? MovieError("Could not finish the recording.") }
        return (stop - origin).seconds
    }

    public func cancel() { live?.cancel(); if writer.status == .writing { writer.cancelWriting() } }
}

public enum Audio {
    /// Silences a buffer in place: muting keeps the track's timing intact.
    public static func silence(_ sb: CMSampleBuffer) {
        guard let b = CMSampleBufferGetDataBuffer(sb) else { return }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: b, offsetIntoDestination: 0, dataLength: CMBlockBufferGetDataLength(b))
    }
    /// 0...1, for the level meter.
    public static func level(_ sb: CMSampleBuffer) -> Float {
        guard let asbd = sb.formatDescription?.audioStreamBasicDescription, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32 else { return 0 }
        var peak: Float = 0
        try? sb.withAudioBufferList { list, _ in
            for b in list { for v in UnsafeBufferPointer<Float>(b) { peak = max(peak, abs(v)) } }
        }
        return peak > 0 ? max(0, min(1, (20 * log10(peak) + 50) / 50)) : 0
    }
}
