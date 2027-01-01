import Foundation
import Vision

/// The one way into Vision. After an install macOS spends up to a minute or so preparing
/// its models, and requests that arrive meanwhile can fail, so the first one goes alone.
public enum Recognizer {
    private static let prepared: Void = {
        let c = CGContext(data: nil, width: 400, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 400, height: 120))
        c.setFillColor(CGColor(gray: 0, alpha: 1)); c.textPosition = CGPoint(x: 20, y: 45)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Hello 12345", attributes: [.font: PlatformFont.systemFont(ofSize: 32)])), c)
        let i = c.makeImage()!
        for attempt in 0..<4 {
            let t = VNRecognizeTextRequest(); t.recognitionLevel = .accurate
            if (try? VNImageRequestHandler(cgImage: i).perform([t, VNDetectFaceRectanglesRequest()].map(\.ready))) != nil { return }
            Thread.sleep(forTimeInterval: Double(attempt + 1))
        }
    }()
    /// False only during the first minute or so after an install or update.
    nonisolated(unsafe) public private(set) static var isReady = false
    public static func prepare() { _ = prepared; isReady = true }

    static func retry<T>(_ f: () throws -> T) throws -> T {
        prepare()
        do { return try f() } catch { Thread.sleep(forTimeInterval: 0.3); return try f() }
    }
    static func perform(_ make: () -> [VNRequest], on image: CGImage) throws -> [VNRequest] {
        try retry { let r = make(); try VNImageRequestHandler(cgImage: image).perform(r.map(\.ready)); return r }
    }
}
