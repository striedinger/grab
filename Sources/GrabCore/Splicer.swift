import AVFoundation

/// Exports by making only the stretches that look different and copying the rest as it was
/// recorded, which is many times faster and loses nothing. Video can only be joined at key
/// frames, and only when both sides were encoded alike.
enum Splicer {
    private struct Group { var samples: [CMSampleBuffer], start: CMTime, end: CMTime }
    private enum Piece { case copy(Group, at: CMTime), make(Range<Int>) }

    /// False when it can't be done or wouldn't be worth it; nothing is left behind then.
    static func splice(master: URL, recording r: Recording, to url: URL, work: URL, h264: Bool, fps: Int, mark: Watermark?, stamp: Stamp?,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        let look = FrameRenderer(r, mark: mark, stamp: stamp)
        guard look.mark == nil, look.stamp == nil, look.masks.isEmpty else { return false }   // these are on every frame
        let asset = AVURLAsset(url: master, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first, let format = try await track.load(.formatDescriptions).first,
              let groups = try groups(asset, track, duration: r.duration) else { return false }

        let a = try await Exporter.assemble(master: master, recording: r, fps: fps, mark: mark, stamp: stamp)
        let total = try await a.asset.load(.duration), ticks = max(1, Int((total.seconds * Double(fps)).rounded(.down)))
        func plain(_ a: Double, _ b: Double) -> Bool {
            var t = a; while t < b { if !look.plain(at: t) { return false }; t += 1 / Double(fps) }
            return look.plain(at: b - 0.001)
        }
        // Whole groups inside a kept stretch, with nothing drawn on them, are copied. They have to
        // start on a frame of the finished video's clock, or the join would show.
        var pieces: [Piece] = [], next = 0, copied = 0.0, out = 0.0
        func make(to n: Int) { if n > next { pieces.append(.make(next..<n)); next = n } }
        for s in r.timeMap.kept {
            for g in groups where g.start.seconds >= s.start - 0.0005 && g.end.seconds <= s.end + 0.0005 {
                let a = out + g.start.seconds - s.start, b = a + (g.end - g.start).seconds
                // The first one made after a copy starts on the next tick, so a copy may cover part of one.
                let first = Int((a * Double(fps) - 0.001).rounded(.up)), last = min(ticks, Int((b * Double(fps) - 0.001).rounded(.up)))
                guard last > first, first >= next, plain(a, b) else { continue }
                make(to: first)
                pieces.append(.copy(g, at: CMTime(seconds: a, preferredTimescale: 90_000))); next = last; copied += b - a
            }
            out += s.length
        }
        make(to: ticks)
        let made = pieces.compactMap { if case .make(let t) = $0 { t } else { nil } }
        guard copied > total.seconds * 0.15, made.count <= 60 else { return false }

        // Make the missing stretches.
        let amount = Double(max(1, made.reduce(0) { $0 + $1.count }))
        var parts: [[CMSampleBuffer]] = [], done = 0
        for (n, t) in made.enumerated() {
            let u = work.appendingPathComponent("part-\(n).mp4"), before = Double(done) / amount, share = Double(t.count) / amount
            try await Exporter.transcode(master: master, recording: r, to: u, h264: h264, fps: fps, mark: mark, stamp: stamp, part: t) { p in progress((before + p * share) * 0.95) }
            try Task.checkCancellation()
            let p = AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let pt = try await p.loadTracks(withMediaType: .video).first, let f = try await pt.load(.formatDescriptions).first, alike(f, format),
                  let g = try Splicer.groups(p, pt, duration: Double(t.count) / Double(fps)) else { return false }
            parts.append(g.flatMap(\.samples)); done += t.count
        }

        // Put everything together with the sound.
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        video.expectsMediaDataInRealTime = false; writer.add(video)
        let reader = try AVAssetReader(asset: a.asset), audio = a.asset.tracks(withMediaType: .audio)
        var sound: (AVAssetReaderOutput, AVAssetWriterInput)?
        if !audio.isEmpty {
            let o = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: VideoSettings.pcm), i = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio(channels: 2))
            o.audioMix = a.audioMix; o.alwaysCopiesSampleData = false; i.expectsMediaDataInRealTime = false
            reader.add(o); writer.add(i); sound = (o, i)
            guard reader.startReading() else { throw reader.error ?? MovieError("Could not read the recording.") }
        }
        var frames: [CMSampleBuffer] = [], last = CMTime.invalid, partIndex = 0
        for p in pieces {
            let samples: [CMSampleBuffer], shift: CMTime
            switch p {
            case .copy(let g, let at): samples = g.samples; shift = at - g.start
            case .make(let t): samples = parts[partIndex]; partIndex += 1; shift = CMTime(value: CMTimeValue(t.lowerBound), timescale: CMTimeScale(fps)) - (samples.first?.presentationTimeStamp ?? .zero)
            }
            for s in samples {
                let t = s.presentationTimeStamp + shift
                guard !last.isValid || t > last else { return false }
                guard let n = try retimed(s, to: t, format) else { return false }
                frames.append(n); last = t
            }
        }
        guard writer.startWriting() else { throw writer.error ?? MovieError("Could not write the video.") }
        writer.startSession(atSourceTime: .zero)
        nonisolated(unsafe) let w = writer, all = frames, s = sound
        await withTaskGroup(of: Void.self) { g in
            nonisolated(unsafe) var n = 0
            g.addTask { await pump(video, w) { n < all.count ? { n += 1; return all[n - 1] }() : nil } }
            if let (o, i) = s { nonisolated(unsafe) let o = o, i = i; g.addTask { await pump(i, w) { o.copyNextSampleBuffer() } } }
        }
        if Task.isCancelled { writer.cancelWriting(); throw CancellationError() }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? MovieError("Export failed.") }
        writer.endSession(atSourceTime: total)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MovieError("Export failed.") }
        return true
    }

    private static func pump(_ i: AVAssetWriterInput, _ w: AVAssetWriter, _ next: @escaping () -> CMSampleBuffer?) async {
        nonisolated(unsafe) let i = i, w = w, next = next
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            nonisolated(unsafe) var over = false
            i.requestMediaDataWhenReady(on: DispatchQueue(label: "splice", qos: .userInitiated)) {
                while !over, i.isReadyForMoreMediaData {
                    if w.status == .writing, let s = next(), i.append(s) { continue }
                    over = true; i.markAsFinished(); done.resume()
                }
            }
        }
    }

    /// The video as stored, split at its key frames. Nil if frames were stored out of order.
    private static func groups(_ asset: AVAsset, _ track: AVAssetTrack, duration: Double) throws -> [Group]? {
        let reader = try AVAssetReader(asset: asset), out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(out); guard reader.startReading() else { throw reader.error ?? MovieError("Could not read the recording.") }
        var all: [Group] = [], last = CMTime.invalid
        while let s = out.copyNextSampleBuffer() {
            guard s.numSamples > 0 else { continue }
            let t = s.presentationTimeStamp
            guard s.numSamples == 1, !last.isValid || t > last, !s.decodeTimeStamp.isValid || s.decodeTimeStamp == t else { return nil }
            last = t
            let dependent = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]])?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            if !dependent { if !all.isEmpty { all[all.count - 1].end = t }; all.append(Group(samples: [s], start: t, end: t)) }
            else if all.isEmpty { return nil } else { all[all.count - 1].samples.append(s) }
        }
        guard !all.isEmpty, reader.status != .failed else { return nil }
        all[all.count - 1].end = CMTimeMaximum(last, CMTime(seconds: duration, preferredTimescale: 90_000))
        return all
    }
    private static func retimed(_ s: CMSampleBuffer, to t: CMTime, _ f: CMFormatDescription) throws -> CMSampleBuffer? {
        guard let d = s.dataBuffer else { return nil }
        let n = try CMSampleBuffer(dataBuffer: d, formatDescription: f, numSamples: 1, sampleTimings: [CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: t, decodeTimeStamp: .invalid)], sampleSizes: [CMSampleBufferGetSampleSize(s, at: 0)])
        if let from = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]])?.first, let to = CMSampleBufferGetSampleAttachmentsArray(n, createIfNecessary: true) as? [NSMutableDictionary] {
            for (k, v) in from { to.first?[k as String] = v }
        }
        return n
    }
    /// Same size and same decoder settings, so one can follow the other in a single track.
    static func alike(_ a: CMFormatDescription, _ b: CMFormatDescription) -> Bool {
        func atoms(_ f: CMFormatDescription) -> NSDictionary? { CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? NSDictionary }
        let x = CMVideoFormatDescriptionGetDimensions(a), y = CMVideoFormatDescriptionGetDimensions(b)
        guard CMFormatDescriptionGetMediaSubType(a) == CMFormatDescriptionGetMediaSubType(b), x.width == y.width, x.height == y.height, let p = atoms(a), let q = atoms(b) else { return false }
        return ["hvcC", "avcC"].contains { k in if let m = p[k] as? Data, let n = q[k] as? Data { m == n } else { false } }
    }
}
