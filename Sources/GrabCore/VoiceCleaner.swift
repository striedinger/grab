import AVFoundation
import AudioToolbox

/// Takes the room out of a voice and evens out its volume, on this Mac. Works along while
/// recording, so there is almost nothing left to do at the end. Any thread; calls are queued.
public final class VoiceCleaner: @unchecked Sendable {
    public static let rate = 48_000.0
    private let queue = DispatchQueue(label: "voice", qos: .userInitiated)
    private let engine = AVAudioEngine(), format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    private let feed: AVAudioPCMBuffer, out: AVAudioPCMBuffer, chunk = 4096
    private let raw: URL, file: FileHandle, latency: Int
    /// `length` is how far the input has come, `written` what is on disk, both in samples.
    private var waiting: [Float] = [], length = 0, skip: Int, written = 0, failure: Error?

    public init() throws {
        let iso = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(iso)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(chunk))
        engine.connect(engine.inputNode, to: iso, format: format); engine.connect(iso, to: engine.mainMixerNode, format: format)
        AudioUnitSetParameter(iso.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, Float(kAUSoundIsolationSoundType_HighQualityVoice), 0)
        AudioUnitSetParameter(iso.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0)
        feed = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))!; out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))!
        let feed = feed
        guard engine.inputNode.setManualRenderingInputPCMFormat(format, inputBlock: { n in feed.frameLength = n; return feed.audioBufferList }) else { throw MovieError("The voice could not be cleaned up.") }
        try engine.start()
        latency = Int((iso.auAudioUnit.latency * Self.rate).rounded()); skip = latency
        raw = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: raw.path, contents: nil)
        file = try FileHandle(forUpdating: raw)
    }
    deinit { engine.stop(); try? file.close(); try? FileManager.default.removeItem(at: raw) }

    /// Mono samples at 48 kHz that belong `time` seconds into the recording.
    public func add(_ s: [Float], at time: Double) {
        queue.async { [self] in
            let at = Int((time * Self.rate).rounded()), gap = at - length
            // Clocks wobble by a few samples; only a real gap is filled.
            if gap > 480 { push([Float](repeating: 0, count: gap)) }
            push(gap < -480 ? Array(s.dropFirst(-gap)) : s)
        }
    }
    private func catchUp() async { await withCheckedContinuation { k in queue.async { k.resume() } } }
    private func push(_ s: [Float]) {
        waiting += s; length += s.count
        var i = 0
        while waiting.count - i >= chunk { render(waiting[i..<(i + chunk)]); i += chunk }
        if i > 0 { waiting.removeFirst(i) }
    }
    private func render(_ s: ArraySlice<Float>) {
        guard failure == nil else { return }
        s.withUnsafeBufferPointer { feed.floatChannelData![0].update(from: $0.baseAddress!, count: chunk) }
        do {
            guard try engine.renderOffline(AVAudioFrameCount(chunk), to: out) == .success else { throw MovieError("The voice could not be cleaned up.") }
            let drop = min(skip, chunk); skip -= drop
            let keep = UnsafeBufferPointer(start: out.floatChannelData![0] + drop, count: chunk - drop).map { Int16(max(-1, min(1, $0)) * 32767) }
            try keep.withUnsafeBytes { try file.write(contentsOf: Data($0)) }
            written += keep.count
        } catch { failure = error }
    }

    /// Writes the finished voice, exactly as long as the recording.
    public func finish(duration: Double, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in queue.async { c.resume(with: Result { try self.end(Int((duration * Self.rate).rounded()), url) }) } }
    }
    private func end(_ total: Int, _ url: URL) throws {
        if length < total { push([Float](repeating: 0, count: total - length)) }
        while written < total, failure == nil { push([Float](repeating: 0, count: chunk)) }
        if let failure { throw failure }
        try file.synchronize()
        let d = try Data(contentsOf: raw, options: .mappedIfSafe)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try autoreleasepool {
            // Lossless, as it is compressed once more when the video is made.
            let o = try AVAudioFile(forWriting: tmp, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16], commonFormat: .pcmFormatFloat32, interleaved: false)
            try d.withUnsafeBytes { b in
                let s = b.bindMemory(to: Int16.self), gain = Self.gains(s, total), hop = Self.hop
                let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop * 100))!, to = buf.floatChannelData![0]
                var i = 0
                while i < total {
                    let n = min(hop * 100, total - i)
                    for k in 0..<n {
                        let x = Float(i + k) / Float(hop) - 0.5, g = max(0, min(gain.count - 1, Int(x.rounded(.down)))), f = max(0, min(1, x - Float(g)))
                        let v = gain[g] + (gain[min(g + 1, gain.count - 1)] - gain[g]) * f
                        to[k] = max(-0.97, min(0.97, Float(s[i + k]) / 32767 * v))
                    }
                    buf.frameLength = AVAudioFrameCount(n); try o.write(from: buf); i += n
                }
            }
        }
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) } else { try FileManager.default.moveItem(at: tmp, to: url) }
    }

    // MARK: Volume

    static let hop = 960, target: Float = -18   // 20 ms; dBFS while speaking
    /// How much louder each 20 ms should be, looking at the speech a second and a half around it.
    static func gains(_ s: UnsafeBufferPointer<Int16>, _ total: Int) -> [Float] {
        let n = max(1, (total + hop - 1) / hop)
        var power = [Float](repeating: 0, count: n), peak = power
        for i in 0..<n {
            var e: Float = 0, p: Float = 0
            let from = i * hop, to = min(total, from + hop)
            for k in from..<max(from, to) { let v = Float(s[k]) / 32767; e += v * v; p = max(p, abs(v)) }
            power[i] = e / Float(hop); peak[i] = p
        }
        // Speech is what stands within 25 dB of the loud parts; pauses mustn't be pumped up.
        let loud = power.sorted(by: >)[min(n - 1, n / 20)], floor = max(loud * 0.003, 1e-6)
        var sum: Float = 0, count = 0, out = [Float](repeating: 0, count: n), known: Float?
        let reach = 75
        for i in 0..<n {
            if i == 0 { for k in 0..<min(n, reach) where power[k] > floor { sum += power[k]; count += 1 } }
            if i + reach < n, power[i + reach] > floor { sum += power[i + reach]; count += 1 }
            if i - reach - 1 >= 0, power[i - reach - 1] > floor { sum -= power[i - reach - 1]; count -= 1 }
            if count >= 5 { known = pow(10, max(-12, min(24, target - 10 * log10(max(1e-9, sum / Float(count))))) / 20) }
            out[i] = known ?? 0
        }
        let start = out.first { $0 > 0 } ?? 1
        for i in 0..<n where out[i] == 0 { out[i] = start }
        // Never into distortion, turning down just before the peak.
        let room = zip(out, peak).map { $1 * $0 > 0.9 ? 0.9 / $1 : $0 }
        return (0..<n).map { i in (max(0, i - 2)...min(n - 1, i + 2)).map { room[$0] }.min()! }
    }

    /// For recordings that were made without it.
    public static func clean(master: URL, duration: Double, to url: URL) async throws {
        let asset = AVURLAsset(url: master)
        guard let t = try await asset.loadTracks(withMediaType: .audio).first else { throw MovieError("This recording has no voice.") }
        let c = try VoiceCleaner(), r = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        r.add(o)
        guard r.startReading() else { throw r.error ?? MovieError("Could not read the recording.") }
        var ahead = 0
        while let sb = o.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let s = Audio.mono(sb) else { continue }
            c.add(s, at: sb.presentationTimeStamp.seconds); ahead += s.count
            // Reading is much faster than cleaning, so never more than a few seconds wait in memory.
            if ahead > Int(rate) * 5 { ahead = 0; await c.catchUp() }
        }
        if r.status == .failed { throw r.error ?? MovieError("Could not read the recording.") }
        try await c.finish(duration: duration, to: url)
    }
    /// Next to the recording it belongs to.
    public static func url(for master: URL) -> URL { master.deletingPathExtension().appendingPathExtension("m4a") }
}

extension Audio {
    /// Nil unless the buffer holds 48 kHz floating point samples.
    public static func mono(_ sb: CMSampleBuffer) -> [Float]? {
        guard let f = sb.formatDescription?.audioStreamBasicDescription, f.mSampleRate == VoiceCleaner.rate, f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32 else { return nil }
        let n = sb.numSamples
        var out = [Float](repeating: 0, count: n), voices = 0
        try? sb.withAudioBufferList { list, _ in
            for b in list {
                let c = max(1, Int(b.mNumberChannels)), p = UnsafeBufferPointer<Float>(b)
                for k in 0..<c { for i in 0..<min(n, p.count / c) { out[i] += p[i * c + k] } }
                voices += c
            }
        }
        guard voices > 0 else { return nil }
        if voices > 1 { let k = 1 / Float(voices); for i in 0..<n { out[i] *= k } }
        return out
    }
}
