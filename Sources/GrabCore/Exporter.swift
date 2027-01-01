import AVFoundation
import CoreImage

public enum Exporter {
    public struct Assembly { public let asset: AVComposition; public let audioMix: AVAudioMix?; public let video: AVVideoComposition? }

    /// Builds a playable, edited version. The editor previews exactly what gets exported.
    public static func assemble(master: URL, recording r: Recording, fps: Int = 30, mark: Watermark? = nil, stamp: Stamp? = nil, picture: URL? = nil) async throws -> Assembly {
        let asset = AVURLAsset(url: master, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let comp = AVMutableComposition()   // keeps its own reference to every file it uses
        let spans = r.timeMap.kept
        guard !spans.isEmpty else { throw MovieError("Everything has been cut from this recording.") }
        func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }

        // The cleaned voice takes the microphone's place, which is always the first sound.
        let clean = VoiceCleaner.url(for: master), voiceAsset = r.hasMic && r.hasCleanVoice && FileManager.default.fileExists(atPath: clean.path) ? AVURLAsset(url: clean, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]) : nil
        // The picture may already be finished, in a file of its own.
        let drawn = picture.map { AVURLAsset(url: $0, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]) }
        for type in [AVMediaType.video, .audio] {
            var tracks = try await asset.loadTracks(withMediaType: type)
            if type == .audio, !tracks.isEmpty, let v = try await voiceAsset?.loadTracks(withMediaType: .audio).first { tracks[0] = v }
            if type == .video, let drawn { tracks = try await drawn.loadTracks(withMediaType: .video) }
            for t in tracks {
                guard let out = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                let available = try await t.load(.timeRange)
                var at = CMTime.zero
                for s in spans {
                    let want = CMTimeRange(start: cm(s.start), end: cm(s.end))
                    let have = want.intersection(available)
                    if have.duration > .zero { try out.insertTimeRange(have, of: t, at: at + (have.start - want.start)) }
                    at = at + want.duration
                }
            }
        }

        var mix: AVAudioMix?
        let audio = comp.tracks(withMediaType: .audio)
        if audio.count > 1 {
            // Keep the voice in front of whatever the computer is playing.
            let m = AVMutableAudioMix()
            m.inputParameters = audio.enumerated().map { i, t in
                let p = AVMutableAudioMixInputParameters(track: t)
                p.setVolume(i == 0 ? 1 : 0.55, at: .zero)
                return p
            }
            mix = m
        }

        return Assembly(asset: comp, audioMix: mix, video: picture == nil ? layers(on: comp, recording: r, fps: fps, mark: mark, stamp: stamp) : nil)
    }
    /// Everything drawn on the video, for playing it. On its own, so a look can change without loading the video again.
    public static func layers(on asset: AVAsset, recording r: Recording, fps: Int, mark: Watermark?, stamp: Stamp?) -> AVVideoComposition? {
        guard r.needsVideoRender else { return nil }
        let renderer = FrameRenderer(r, mark: mark, stamp: stamp), context = OverlayRenderer.context()
        let v = AVMutableVideoComposition(asset: asset) { req in
            req.finish(with: renderer.render(req.sourceImage, outputTime: req.compositionTime.seconds), context: context)
        }
        v.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return v
    }

    /// Does the least work that gives a correct file: clone, remix audio only, or render.
    /// `picture` is the finished video without sound, when it was made while recording. It is used up.
    /// `place` puts the finished file where it belongs by then; without it, that is `url`.
    public static func export(master: URL, recording r: Recording, to url: URL, h264: Bool, fps: Int = 30, mark: Watermark? = nil, stamp: Stamp? = nil, picture: URL? = nil,
                              place: (@MainActor (URL) throws -> Void)? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        defer { if let picture { try? FileManager.default.removeItem(at: picture) } }
        // Never hand over a file that was meant to be private but wasn't checked.
        if r.isPrivate, r.masks == nil { throw MovieError("This recording hasn't been checked for private info yet.") }
        // A folder of its own, as the system's video writer leaves scratch files beside its output
        // and may not get round to removing them after a cancel.
        let work = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)"), tmp = work.appendingPathComponent("export.mp4")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        if !r.needsVideoRender && !r.needsAudioMix {
            try FileManager.default.copyItem(at: master, to: tmp)
        } else if r.needsVideoRender, !r.hasTimeEdits, let picture {
            if r.hasMic || r.hasSystemAudio { try await transcode(master: master, recording: r, to: tmp, h264: h264, fps: fps, mark: nil, stamp: nil, picture: picture, progress: progress) }
            else { try FileManager.default.moveItem(at: picture, to: tmp) }
        } else if r.needsVideoRender, try await Splicer.splice(master: master, recording: r, to: tmp, work: work, h264: h264, fps: fps, mark: mark, stamp: stamp, progress: progress) {
            // Done, with the untouched stretches copied.
        } else {
            try await transcode(master: master, recording: r, to: tmp, h264: h264, fps: fps, mark: mark, stamp: stamp, progress: progress)
        }
        try Task.checkCancellation()
        if let place { try await place(tmp) } else if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
        progress(1)
    }

    /// `part` renders only that stretch of the finished video, without sound.
    static func transcode(master: URL, recording r: Recording, to url: URL, h264: Bool, fps: Int, mark: Watermark?, stamp: Stamp?, part: Range<Int>? = nil, picture: URL? = nil,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let a = try await assemble(master: master, recording: r, fps: fps, mark: mark, stamp: stamp, picture: picture)
        let whole = try await a.asset.load(.duration), tick = CMTime(value: 1, timescale: CMTimeScale(fps))
        let from = part.map { CMTimeMultiply(tick, multiplier: Int32($0.lowerBound)) } ?? .zero
        let total = part.map { CMTimeMultiply(tick, multiplier: Int32($0.count)) } ?? whole
        let reader = try AVAssetReader(asset: a.asset)
        if part != nil { reader.timeRange = CMTimeRange(start: from, duration: CMTimeMinimum(total + tick, whole - from)) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        guard let vt = a.asset.tracks(withMediaType: .video).first else { throw MovieError("The recording has no video.") }

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [], painter: Painter?
        if a.video != nil {
            let out = AVAssetReaderTrackOutput(track: vt, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            let size = try await vt.load(.naturalSize), w = Int(size.width), h = Int(size.height)
            pairs.append((out, AVAssetWriterInput(mediaType: .video, outputSettings: VideoSettings.video(width: w, height: h, h264: h264, fps: fps, camera: r.camera != nil))))
            painter = try Painter(source: out, renderer: FrameRenderer(r, mark: mark, stamp: stamp), width: w, height: h, fps: fps, ticks: part ?? 0..<max(1, Int((total.seconds * Double(fps)).rounded(.down))))
        } else {
            let hint = try await vt.load(.formatDescriptions).first
            pairs.append((AVAssetReaderTrackOutput(track: vt, outputSettings: nil),
                          AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)))
        }
        let audio = a.asset.tracks(withMediaType: .audio)
        if !audio.isEmpty, part == nil {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: VideoSettings.pcm)
            out.audioMix = a.audioMix
            pairs.append((out, AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio(channels: 2))))
        }
        for (o, i) in pairs {
            o.alwaysCopiesSampleData = false
            i.expectsMediaDataInRealTime = false
            reader.add(o); writer.add(i)
        }
        guard reader.startReading() else { throw reader.error ?? MovieError("Could not read the recording.") }
        guard writer.startWriting() else { throw writer.error ?? MovieError("Could not write the video.") }
        writer.startSession(atSourceTime: from)

        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { g in
                for (n, (o, i)) in pairs.enumerated() {
                    let q = DispatchQueue(label: "export.\(n)", qos: .userInitiated)
                    nonisolated(unsafe) let o = o, i = i, writer = writer, painter = n == 0 ? painter : nil
                    g.addTask {
                        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                            var finished = false
                            i.requestMediaDataWhenReady(on: q) {
                                while !finished && i.isReadyForMoreMediaData {
                                    if writer.status == .writing, let sb = painter.map({ $0.next() }) ?? o.copyNextSampleBuffer(), i.append(sb) {
                                        if n == 0, total.seconds > 0 { progress(min(0.99, (sb.presentationTimeStamp - from).seconds / total.seconds)) }
                                    } else {
                                        finished = true; i.markAsFinished(); done.resume()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } onCancel: { reader.cancelReading() }

        if Task.isCancelled { writer.cancelWriting(); throw CancellationError() }
        if let e = painter?.error { writer.cancelWriting(); throw e }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? MovieError("Export failed.") }
        writer.endSession(atSourceTime: from + total)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MovieError("Export failed.") }
    }
}

/// Produces the finished frames in order, skipping every moment that looks like the one
/// before it. Screen recordings are still most of the time, so that is most of them.
private final class Painter: @unchecked Sendable {
    private(set) var error: Error?
    private let source: AVAssetReaderTrackOutput, renderer: FrameRenderer, fps: Int, ticks: Range<Int>
    private let context = OverlayRenderer.context(), space = CGColorSpace(name: CGColorSpace.itur_709)!
    private var pool: CVPixelBufferPool?, format: CMFormatDescription?
    private var tick = 0, current: CMSampleBuffer?, upcoming: CMSampleBuffer?, shown: (Int, [Double]?)?, index = 0

    init(source: AVAssetReaderTrackOutput, renderer: FrameRenderer, width: Int, height: Int, fps: Int, ticks: Range<Int>) throws {
        self.source = source; self.renderer = renderer; self.fps = fps; self.ticks = ticks; tick = ticks.lowerBound
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pool)
        guard pool != nil else { throw MovieError("Not enough memory to export.") }
    }

    private func pull() -> CMSampleBuffer? {
        while let s = source.copyNextSampleBuffer() { if s.imageBuffer != nil { return s } }
        return nil
    }
    /// Frames on their way: several are drawn at once, and handed over in order.
    private var line: [(CMSampleBuffer, CIRenderTask?, CMSampleBuffer?)] = [], ended = false
    func next() -> CMSampleBuffer? {
        while !ended, error == nil, line.count < 5 { if !queueOne() { ended = true } }
        guard error == nil, !line.isEmpty else { return nil }
        let (out, task, _) = line.removeFirst()
        do { _ = try task?.waitUntilCompleted() } catch { self.error = error; return nil }
        return out
    }
    private func queueOne() -> Bool {
        if current == nil { current = pull(); upcoming = pull() }
        while tick < ticks.upperBound {
            let time = CMTime(value: CMTimeValue(tick), timescale: CMTimeScale(fps)), last = tick == ticks.upperBound - 1
            tick += 1
            while let u = upcoming, u.presentationTimeStamp <= time { current = u; upcoming = pull(); index += 1 }
            let look = renderer.look(at: time.seconds)
            // The last moment is always written: a track ends with its last frame.
            if !last, let s = shown, s.0 == index, let look, s.1 == look { continue }
            shown = (index, look)
            return autoreleasepool { paint(time) }
        }
        return false
    }
    private func paint(_ time: CMTime) -> Bool {
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        if renderer.plain(at: time.seconds), let c = current {
            do { line.append((try CMSampleBuffer(copying: c, withNewTiming: [timing]), nil, nil)); return true } catch { self.error = error; return false }
        }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &out)
        guard let from = current?.imageBuffer, let out else { error = MovieError("Could not draw a frame."); return false }
        for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] { CVBufferSetAttachment(out, k, v, .shouldPropagate) }
        // Out in exactly the space it came in, or every colour shifts a little.
        let input = CIImage(cvPixelBuffer: from), img = renderer.render(input, outputTime: time.seconds)
        let to = CIRenderDestination(pixelBuffer: out); to.colorSpace = input.colorSpace ?? space
        do {
            let task = try context.startTask(toRender: img, from: img.extent, to: to, at: .zero)
            if format == nil { format = try CMVideoFormatDescription(imageBuffer: out) }
            line.append((try CMSampleBuffer(imageBuffer: out, formatDescription: format!, sampleTiming: timing), task, current))
            return true
        } catch { self.error = error; return false }
    }
}
