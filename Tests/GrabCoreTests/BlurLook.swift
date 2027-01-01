import AppKit
import CoreImage
import XCTest
@testable import GrabCore
/// BLUR_OUT=/file.png draws text at several sizes with the picture's blur above and the video's below.
final class BlurLook: XCTestCase {
    func testDraw() throws {
        guard let out = ProcessInfo.processInfo.environment["BLUR_OUT"] else { throw XCTSkip("BLUR_OUT not set") }
        let w = 1400, h = 520, c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(gray: 0.95, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        var rects: [CGRect] = []; var y = 20.0
        for (s, t) in [(22, "maria.gonzalez@example.com"), (26, "Card 4242 4242 4242 4242"), (36, "Account 88213377"), (60, "+1 415 555 0134")] as [(CGFloat, String)] {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: s), .foregroundColor: s == 22 ? NSColor.systemBlue : .black], z = (t as NSString).size(withAttributes: a)
            (t as NSString).draw(at: CGPoint(x: 30, y: y), withAttributes: a); rects.append(CGRect(x: 30 / Double(w), y: y / Double(h), width: z.width / Double(w), height: z.height / Double(h))); y += z.height + 14
        }
        NSGraphicsContext(cgContext: c, flipped: true); NSGradient(colors: [.systemPink, .systemGreen, .systemIndigo])!.draw(in: CGRect(x: 900, y: 20, width: 400, height: 400), angle: 45); ("Photo" as NSString).draw(at: CGPoint(x: 1000, y: 180), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 70)])
        rects.append(CGRect(x: 900 / Double(w), y: 20 / Double(h), width: 400 / Double(w), height: 400 / Double(h)))
        NSGraphicsContext.restoreGraphicsState()
        let i = c.makeImage()!, still = Privacy.hide(rects.map { Privacy.Hit(rect: $0, key: "") }, in: i)!, ctx = CIContext(options: [.workingColorSpace: NSNull()])
        let video = ctx.createCGImage(Privacy.hide(rects, in: CIImage(cgImage: i, options: [.colorSpace: NSNull()])), from: CGRect(x: 0, y: 0, width: w, height: h))!
        let o = CGContext(data: nil, width: w, height: h * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        o.draw(still, in: CGRect(x: 0, y: h, width: w, height: h)); o.draw(video, in: CGRect(x: 0, y: 0, width: w, height: h))
        try NSBitmapImageRep(cgImage: o.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    }
}
