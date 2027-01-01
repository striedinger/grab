import CoreGraphics
import Foundation

// Everything here uses source time (seconds from the first frame) and
// normalized top-left coordinates, so it is independent of size and of cuts.

public struct Stroke: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case freehand, box, pulse, arrow, spotlight, text }
    public var id = UUID()
    public var kind: Kind
    public var points: [CGPoint]
    public var times: [Double]
    public var text: String?
    /// Nil in recordings from before there was a choice.
    public var color: Ink?
    public var ink: Ink { color ?? .red }
    /// When it starts to fade; nil for a moment after it was drawn.
    public var until: Double?
    public init(kind: Kind, points: [CGPoint], times: [Double], text: String? = nil, until: Double? = nil, color: Ink? = nil) {
        self.color = color
        self.kind = kind; self.points = points; self.times = times; self.text = text; self.until = until
    }
    /// The same mark, earlier or later.
    public func moved(by d: Double) -> Stroke { var s = self; s.times = times.map { $0 + d }; s.until = (until ?? (times.last ?? 0) + Self.hold) + d; return s }
    /// Host times turned into recording times.
    public func since(_ zero: Double) -> Stroke { var s = self; s.times = times.map { max(0, $0 - zero) }; s.until = until.map { max(0, $0 - zero) }; return s }
    public static let hold = 2.0
    public static let fade = 0.4
    public var start: Double { times.first ?? 0 }
    public var end: Double { (until ?? (times.last ?? 0) + Self.hold) + Self.fade }

    public func opacity(at t: Double) -> Double {
        guard t >= start, t < end else { return 0 }
        let fadeStart = end - Self.fade
        return t <= fadeStart ? 1 : max(0, (end - t) / Self.fade)
    }
}

public struct Click: Codable, Equatable, Sendable {
    public var point: CGPoint
    public var time: Double
    public init(point: CGPoint, time: Double) { self.point = point; self.time = time }
    public static let duration = 0.45
}

public struct CursorSample: Codable, Equatable, Sendable {
    public var point: CGPoint
    public var time: Double
    public init(point: CGPoint, time: Double) { self.point = point; self.time = time }
}

public struct Word: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var text: String
    public var start: Double
    public var end: Double
    public init(id: Int, text: String, start: Double, end: Double) {
        self.id = id; self.text = text; self.start = start; self.end = end
    }
}

public struct Span: Codable, Equatable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    public var length: Double { max(0, end - start) }
}

/// A recording: the clean video plus everything layered on it.
public struct Recording: Codable, Equatable, Sendable {
    public var id: UUID
    public var duration: Double
    public var hasMic: Bool
    public var hasSystemAudio: Bool
    public var strokes: [Stroke] = []
    public var clicks: [Click] = []
    public var cursor: [CursorSample] = []
    public var words: [Word]? = nil

    // Edits
    public var trim: Span
    public var cuts: [Span] = []
    public var deletedWords: Set<Int> = []
    public var showStrokes = true
    public var showClicks = false
    public var autoZoom = false
    public var showCaptions = false
    /// Placed by hand, or made from clicks and then changed.
    public var zooms: [FocusZoom]? = nil
    /// Privacy mode. `masks` stays nil until the recording has been scanned.
    public var hidePrivate: Bool? = nil
    public var masks: [Privacy.Mask]? = nil
    /// Where your camera picture was; nil when it was off.
    public var camera: [CameraSpot]? = nil
    public var watermarked: Bool? = nil
    /// Shortcuts pressed; nil when they weren't watched for.
    public var keys: [KeyPress]? = nil
    public var keysHidden: Bool? = nil
    public var showKeys: Bool { get { !(keysHidden ?? false) } set { keysHidden = !newValue } }
    public var voiceCleaned: Bool? = nil
    /// What captions are shown in, nil for as spoken, and each one's translation.
    public var captionLanguage: String? = nil
    public var translations: [String: String]? = nil
    /// Made from the narration, to paste next to the video.
    public var writeUp: String? = nil
    public var hasCleanVoice: Bool { get { voiceCleaned ?? false } set { voiceCleaned = newValue } }
    /// Set while it is being recorded, so one that was cut short can be told from the rest.
    public var unfinished: Bool? = nil
    public var isUnfinished: Bool { get { unfinished ?? false } set { unfinished = newValue ? true : nil } }
    /// Whether both give the same video.
    public func looksLike(_ o: Recording) -> Bool {
        func bare(_ r: Recording) -> Recording {
            var r = r
            r.writeUp = nil; r.unfinished = nil
            if !r.showCaptions { r.translations = nil; r.captionLanguage = nil; if r.deletedWords.isEmpty { r.words = nil } }
            if !r.isPrivate { r.masks = nil }
            return r
        }
        return bare(self) == bare(o)
    }
    /// When it was recorded, for the timestamp.
    public var startedAt: Date? = nil
    public var stamped: Bool? = nil
    public var hasStamp: Bool { get { stamped ?? false } set { stamped = newValue } }
    public var hasWatermark: Bool { get { watermarked ?? false } set { watermarked = newValue } }
    public var isPrivate: Bool { get { hidePrivate ?? false } set { hidePrivate = newValue } }

    public init(id: UUID = UUID(), duration: Double, hasMic: Bool, hasSystemAudio: Bool) {
        self.id = id; self.duration = duration
        self.hasMic = hasMic; self.hasSystemAudio = hasSystemAudio
        trim = Span(0, duration)
    }

    public var allCuts: [Span] { cuts + TranscriptTools.cuts(for: deletedWords, in: words ?? [], duration: duration) }
    public var timeMap: TimeMap { TimeMap(trim: trim, cuts: allCuts) }

    /// As spoken, without what was cut or is private.
    public var spokenCaptions: [TranscriptTools.Caption] {
        TranscriptTools.captions(words: words ?? [], deleted: deletedWords).map { isPrivate ? .init(text: Privacy.redact($0.text), span: $0.span) : $0 }
    }
    public var captions: [TranscriptTools.Caption] {
        guard captionLanguage != nil, let t = translations else { return spokenCaptions }
        return spokenCaptions.map { .init(text: t[$0.text] ?? $0.text, span: $0.span) }
    }
    public var narration: String {
        let s = (words ?? []).filter { !deletedWords.contains($0.id) }.map(\.text).joined(separator: " ")
        return isPrivate ? Privacy.redact(s) : s
    }

    public var hasTimeEdits: Bool { trim.start > 0.01 || trim.end < duration - 0.01 || !allCuts.isEmpty }
    public var hasVisualEdits: Bool {
        (showStrokes && !strokes.isEmpty) || (showClicks && !clicks.isEmpty)
            || (isPrivate && !(masks ?? []).isEmpty) || (autoZoom && !clicks.isEmpty) || !(zooms ?? []).isEmpty || (showCaptions && !(words ?? []).isEmpty) || (showKeys && !(keys ?? []).isEmpty)
    }
    public var needsVideoRender: Bool { hasTimeEdits || hasWatermark || hasStamp || hasVisualEdits }
    public var needsAudioMix: Bool { hasMic && (hasSystemAudio || hasCleanVoice) }
}

/// Maps between source time and output time after trimming and cutting.
public struct TimeMap: Equatable, Sendable {
    public let kept: [Span]

    public init(trim: Span, cuts: [Span]) {
        var kept: [Span] = []
        var at = trim.start
        for c in cuts.sorted(by: { $0.start < $1.start }) where c.end > at && c.start < trim.end {
            if c.start > at { kept.append(Span(at, c.start)) }
            at = max(at, c.end)
        }
        if at < trim.end { kept.append(Span(at, trim.end)) }
        // Slivers shorter than about a frame only cause flicker.
        self.kept = kept.filter { $0.length > 0.03 }
    }

    public var outputDuration: Double { kept.reduce(0) { $0 + $1.length } }

    public func source(at output: Double) -> Double {
        var left = output
        for s in kept {
            if left < s.length { return s.start + left }
            left -= s.length
        }
        return kept.last?.end ?? 0
    }

    /// nil when that source moment was cut.
    public func output(at source: Double) -> Double? {
        var acc = 0.0
        for s in kept {
            if source < s.start { return nil }
            if source <= s.end { return acc + source - s.start }
            acc += s.length
        }
        return nil
    }
}

extension Recording {
    /// The part of the picture visible at a source time, for finding what was clicked in the player.
    public func viewport(at t: Double) -> CGRect {
        zoomPlan?.viewport(at: t) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    /// Clicks in removed sections must not move the camera.
    var zoomPlan: ZoomPlan? {
        let z = zooms ?? []
        guard autoZoom || !z.isEmpty else { return nil }
        let map = autoZoom ? timeMap : nil
        return ZoomPlan(clicks: map.map { m in clicks.filter { m.output(at: $0.time) != nil } } ?? [], zooms: z)
    }
}
