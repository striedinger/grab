import AVFoundation
import Speech

/// On-device speech to text with word timings.
public enum Transcriber {
    public static func locale(for preferred: Locale) async -> Locale {
        if let l = await SpeechTranscriber.supportedLocale(equivalentTo: preferred) { return l }
        return Locale(identifier: "en_US")
    }

    public static func words(in url: URL, locale preferred: Locale = .current,
                             status: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [Word] {
        guard SpeechTranscriber.isAvailable else { throw MovieError("This device doesn't support on-device transcription.") }
        let asset = AVURLAsset(url: url)
        // The microphone is the first audio track.
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let t = SpeechTranscriber(locale: await locale(for: preferred), transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
            status("Downloading Apple's speech model…")
            try await req.downloadAndInstall()
        }
        status("Transcribing…")
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw MovieError("No speech model is available for this language.")
        }

        let reader = try AVAssetReader(asset: asset)
        let sd = format.streamDescription.pointee
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: Int(sd.mBitsPerChannel), AVLinearPCMIsFloatKey: sd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? MovieError("Could not read the audio.") }

        let collect = Task {
            var words: [Word] = []
            for try await r in t.results {
                for run in r.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let s = String(r.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if s.isEmpty { continue }
                    if s.allSatisfy(\.isPunctuation), !words.isEmpty { words[words.count - 1].text += s; continue }
                    words.append(Word(id: words.count, text: s, start: range.start.seconds, end: range.end.seconds))
                }
            }
            return words
        }
        let analyzer = SpeechAnalyzer(modules: [t])
        nonisolated(unsafe) let source = out
        let fmt = format
        // Pulled on demand, so a long recording is never decoded into memory at once.
        let input = AsyncStream<AnalyzerInput>(unfolding: {
            while let sb = source.copyNextSampleBuffer() {
                guard sb.numSamples > 0, let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(sb.numSamples)) else { continue }
                b.frameLength = b.frameCapacity
                guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(sb.numSamples), into: b.mutableAudioBufferList) == noErr else { continue }
                return AnalyzerInput(buffer: b, bufferStartTime: sb.presentationTimeStamp)
            }
            return nil
        })
        do {
            if let last = try await analyzer.analyzeSequence(input) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch { collect.cancel(); throw error }
        return try await collect.value
    }
}
