import AVFoundation
import CoreImage
import VideoToolbox

/// The hardware encoder, with settings that match every other file made here, so that stretches
/// from two of them can follow each other in one video. Key frames can be asked for.
final class VideoEncoder: @unchecked Sendable {
    let format: CMFormatDescription
    private let session: VTCompressionSession, lock = NSLock()
    private var waiting = 0
    /// Frames handed over and not finished yet.
    var pending: Int { lock.withLock { waiting } }

    init(width: Int, height: Int, h264: Bool, fps: Int, camera: Bool) throws {
        var s: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC, encoderSpecification: nil,
                                   imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard let s else { throw MovieError("The video encoder isn't available.") }
        session = s
        var p: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true, kVTCompressionPropertyKey_Quality: VideoSettings.quality(h264: h264, camera: camera),
            kVTCompressionPropertyKey_ExpectedFrameRate: fps, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: VideoSettings.keyFrames, kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2, kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            kVTCompressionPropertyKey_ProfileLevel: h264 ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel]
        if !h264 { p[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] = true }
        for (k, v) in p { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
        // One empty frame: it warms the encoder up and says how the video will be stored.
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        guard let b else { throw MovieError("Not enough memory to record.") }
        nonisolated(unsafe) var f: CMFormatDescription?
        VTCompressionSessionEncodeFrame(s, imageBuffer: b, presentationTimeStamp: .zero, duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { _, _, sb in f = sb?.formatDescription }
        VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
        guard let f else { throw MovieError("The video encoder isn't available.") }
        format = f
    }
    deinit { VTCompressionSessionInvalidate(session) }

    /// `done` gets nil when the frame couldn't be encoded.
    func encode(_ b: CVPixelBuffer, at t: CMTime, key: Bool, done: @escaping (CMSampleBuffer?) -> Void) {
        lock.withLock { waiting += 1 }
        let over: (CMSampleBuffer?) -> Void = { [self] s in lock.withLock { waiting -= 1 }; done(s) }
        let e = VTCompressionSessionEncodeFrame(session, imageBuffer: b, presentationTimeStamp: t, duration: .invalid, frameProperties: key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { status, _, sb in over(status == noErr ? sb : nil) }
        if e != noErr { over(nil) }
    }
    func complete() { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
}

/// Puts encoded frames into a file in order, whichever encoder they come from. None may be
/// left out, as later ones build on them.
final class EncodedTrack: @unchecked Sendable {
    let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "track", qos: .userInteractive)
    private var slots: [Int: CMSampleBuffer?] = [:], next = 0, line: [CMSampleBuffer] = []
    init(_ f: CMFormatDescription) { input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: f); input.expectsMediaDataInRealTime = true }
    func put(_ n: Int, _ s: CMSampleBuffer?) {
        queue.async { [self] in
            slots.updateValue(s, forKey: n)
            while let x = slots.removeValue(forKey: next) { if let x { line.append(x) }; next += 1 }
            drain()
        }
    }
    private func drain() { var n = 0; while n < line.count, input.isReadyForMoreMediaData, input.append(line[n]) { n += 1 }; line.removeFirst(n) }
    /// Call once every frame has been put.
    func end(_ w: AVAssetWriter) async {
        while queue.sync(execute: { drain(); return !line.isEmpty }), w.status == .writing { try? await Task.sleep(for: .milliseconds(2)) }
        queue.sync { input.markAsFinished() }
    }
}

/// Makes the finished picture while recording: whenever something is shown on top, those frames
/// are drawn and encoded a second time and take the place of the clean ones. Nothing is left to
/// do at the end. Use from the recording's queue.
final class LivePicture: @unchecked Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).mp4")
    private let writer: AVAssetWriter, track: EncodedTrack, make: () throws -> VideoEncoder
    private let look: FrameRenderer, zero: CMTime
    private let context = OverlayRenderer.context(), paint = DispatchQueue(label: "live.paint", qos: .userInteractive)
    private var pool: CVPixelBufferPool?, encoder: VideoEncoder?, painting = 0, drawing = false
    private let lock = NSLock()
    private var broken = false
    /// Something was drawn, so this differs from the clean video.
    private(set) var used = false
    var isBroken: Bool { lock.withLock { broken } }
    func fail() { lock.withLock { broken = true } }

    init(_ r: Recording, mark: Watermark?, stamp: Stamp?, zero: CMTime, width: Int, height: Int, format: CMFormatDescription, make: @escaping () throws -> VideoEncoder) throws {
        look = FrameRenderer(r, mark: mark, stamp: stamp); self.zero = zero; self.make = make
        track = EncodedTrack(format)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.add(track.input)
        guard writer.startWriting() else { throw writer.error ?? MovieError("Could not write the video.") }
        writer.startSession(atSourceTime: zero)
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pool)
    }
    private func seconds(_ t: CMTime) -> Double { (t - zero).seconds }
    /// Host times, as they are now.
    func show(strokes: [Stroke], keys: [KeyPress]) { look.update(strokes: strokes.map { $0.since(zero.seconds) }, keys: keys.map { KeyPress($0.text, at: $0.time - zero.seconds) }) }
    /// Whether the picture has to change although the screen didn't.
    func changes(from a: CMTime, to b: CMTime) -> Bool { let x = look.look(at: seconds(a)), y = look.look(at: seconds(b)); return x == nil || y == nil ? !(look.plain(at: seconds(a)) && look.plain(at: seconds(b))) : x != y || look.plain(at: seconds(a)) != look.plain(at: seconds(b)) }
    /// Whether the clean video needs a key frame here, as it is left or returned to.
    func turns(at t: CMTime) -> Bool { look.plain(at: seconds(t)) == drawing }

    /// Frame `n`. True when the clean one will do, which then has to be passed to `keep`.
    func add(_ b: CVPixelBuffer, _ n: Int, at t: CMTime) -> Bool {
        guard !isBroken else { return true }
        let plain = look.plain(at: seconds(t)), begins = !plain && !drawing
        drawing = !plain
        if plain { return true }
        used = true
        guard lock.withLock({ painting < 12 }) else { fail(); return true }   // can't keep up: made afterwards instead
        do {
            if encoder == nil { encoder = try make() }
            var out: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &out)
            guard let out, let e = encoder else { fail(); return true }
            let img = CIImage(cvPixelBuffer: b), done = look.render(img, outputTime: seconds(t)), to = CIRenderDestination(pixelBuffer: out)
            for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] { CVBufferSetAttachment(out, k, v, .shouldPropagate) }
            to.colorSpace = img.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)!
            let task = try context.startTask(toRender: done, from: img.extent, to: to, at: .zero)
            lock.withLock { painting += 1 }
            paint.async { [self] in
                _ = b   // until it has been read
                guard (try? task.waitUntilCompleted()) != nil else { lock.withLock { painting -= 1 }; fail(); track.put(n, nil); return }
                e.encode(out, at: t, key: begins) { [self] s in lock.withLock { painting -= 1 }; if s == nil { fail() }; track.put(n, s) }
            }
        } catch { fail(); return true }
        return false
    }
    func keep(_ n: Int, _ s: CMSampleBuffer?) { if s == nil { fail() }; track.put(n, s) }

    /// The finished picture without sound; nil when it is no different or couldn't be made in time.
    func finish(at end: CMTime) async -> URL? {
        await withCheckedContinuation { c in paint.async { self.encoder?.complete(); c.resume() } }
        guard used, !isBroken else { cancel(); return nil }
        await track.end(writer)
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed, !isBroken else { try? FileManager.default.removeItem(at: url); return nil }
        return url
    }
    func cancel() { if writer.status == .writing { writer.cancelWriting() }; try? FileManager.default.removeItem(at: url) }
}
