import CoreImage
import Vision

/// Blurs everything behind you. One per camera, from one thread at a time. Give it the picture
/// at the size it will be shown, which is faster and sharper, and the whole camera picture to look
/// for you in: the model makes more mistakes when it only sees a part.
public final class RoomBlur {
    private let request = VNGeneratePersonSegmentationRequest()
    private let handler = VNSequenceRequestHandler()
    private var steady: [UInt8] = [], w = 0, h = 0, misses = 0, shape = CGSize.zero
    public init() { request.qualityLevel = .balanced; request.outputPixelFormat = kCVPixelFormatType_OneComponent8 }

    /// Where the people in front are, white on black, as the model sees it: small and rough.
    private func people(in i: CIImage) -> CIImage? {
        if shape != i.extent.size { shape = i.extent.size; steady = [] }
        var now: [UInt8]?
        if (try? handler.perform([request], on: i)) != nil, let b = request.results?.first?.pixelBuffer {
            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            w = CVPixelBufferGetWidth(b); h = CVPixelBufferGetHeight(b)
            let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), s = CVPixelBufferGetBytesPerRow(b)
            let m = [UInt8](unsafeUninitializedCapacity: w * h) { o, n in for y in 0..<h { memcpy(o.baseAddress! + y * w, p + y * s, w) }; n = w * h }
            if m.contains(where: { $0 > 100 }) { now = m }
        }
        if let m = now {
            misses = 0
            // Where the model is sure it is followed at once; where it wavers, the last sure answer stays.
            if steady.count == m.count {
                steady.withUnsafeMutableBufferPointer { old in m.withUnsafeBufferPointer { new in
                    for k in 0..<new.count { let a = Int(old[k]), b = Int(new[k]), c = abs(b - 128); let f = min(256, 24 + c * c / 66); old[k] = UInt8(a + (b - a) * f / 256) }
                } }
            } else { steady = m }
        } else {
            // One missed frame shouldn't make you flash into a blur.
            misses += 1
            if misses > 12 { steady = [] }
        }
        // After smoothing, so nothing of someone who just walked off is left either.
        var shown = steady
        guard !steady.isEmpty, Self.keepFront(&shown, w, h) else { return nil }
        let c = CIImage(bitmapData: Data(shown), bytesPerRow: w, size: CGSize(width: w, height: h), format: .L8, colorSpace: nil)
        return c.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.8]).transformed(by: CGAffineTransform(scaleX: i.extent.width / CGFloat(w), y: i.extent.height / CGFloat(h))).cropped(to: i.extent)
    }

    /// Drops passers-by, who are much smaller than you, and fills small gaps such as something
    /// held in front. False if there is nobody. Decided at half size, which is plenty.
    static func keepFront(_ m: inout [UInt8], _ W: Int, _ H: Int) -> Bool {
        let w = W / 2, h = H / 2, n = w * h
        guard n > 0 else { return false }
        var found = false
        m.withUnsafeMutableBufferPointer { m in
            withUnsafeTemporaryAllocation(of: Bool.self, capacity: n) { on in
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: n) { id in
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: n) { stack in
                for y in 0..<h { for x in 0..<w { on[y * w + x] = m[y * 2 * W + x * 2] > 100; id[y * w + x] = 0 } }
                var areas = [0], edges = [false], front = [false]
                for k in 0..<n where id[k] == 0 {
                    let side = on[k], mark = Int32(areas.count)
                    var area = 0, edge = false, top = 1
                    id[k] = mark; stack[0] = Int32(k)
                    while top > 0 {
                        top -= 1
                        let q = Int(stack[top]), x = q % w
                        area += 1
                        if x == 0 || x == w - 1 || q < w || q >= n - w { edge = true }
                        if x > 0, id[q - 1] == 0, on[q - 1] == side { id[q - 1] = mark; stack[top] = Int32(q - 1); top += 1 }
                        if x < w - 1, id[q + 1] == 0, on[q + 1] == side { id[q + 1] = mark; stack[top] = Int32(q + 1); top += 1 }
                        if q >= w, id[q - w] == 0, on[q - w] == side { id[q - w] = mark; stack[top] = Int32(q - w); top += 1 }
                        if q < n - w, id[q + w] == 0, on[q + w] == side { id[q + w] = mark; stack[top] = Int32(q + w); top += 1 }
                    }
                    areas.append(area); edges.append(edge); front.append(side)
                }
                let most = zip(areas, front).map { $1 ? $0 : 0 }.max() ?? 0
                guard most > n / 200 else { return }
                found = true
                let keep = areas.indices.map { front[$0] && areas[$0] * 4 >= most }, fill = areas.indices.map { !front[$0] && !edges[$0] && areas[$0] * 25 < most }
                // Soft values count only close to someone who stays, so nothing is left of the others.
                let reach = 4
                for y in 0..<h { var near = -100; for x in 0..<w { let k = y * w + x; if keep[Int(id[k])] { near = x }; on[k] = x - near <= reach }
                    near = 1 << 20; for x in stride(from: w - 1, through: 0, by: -1) { let k = y * w + x; if keep[Int(id[k])] { near = x }; if near - x <= reach { on[k] = true } } }
                // stack is free again and holds the distance up or down.
                for x in 0..<w { var near = -100; for y in 0..<h { let k = y * w + x; if on[k] { near = y }; stack[k] = y - near <= reach ? 1 : 0 }
                    near = 1 << 20; for y in stride(from: h - 1, through: 0, by: -1) { let k = y * w + x; if on[k] { near = y }; if near - y <= reach { stack[k] = 1 } } }
                for y in 0..<H { let r = min(y / 2, h - 1) * w; for x in 0..<W { let k = r + min(x / 2, w - 1); if fill[Int(id[k])] { m[y * W + x] = 255 } else if stack[k] == 0 { m[y * W + x] = 0 } } }
            } } }
        }
        return found
    }

    private static func ramp(_ i: CIImage, from a: Double, to b: Double) -> CIImage {
        let k = 1 / (b - a), v = CIVector(x: k, y: 0, z: 0, w: 0), o = -a * k
        return i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": v, "inputGVector": v, "inputBVector": v, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: o, y: o, z: o, w: 1)]).applyingFilter("CIColorClamp")
    }

    /// If nobody can be made out, all of it is blurred: better that than showing the room.
    /// `place` takes the whole picture to where it is in `i`.
    public func apply(to i: CIImage, whole: CIImage? = nil, place: CGAffineTransform = .identity) -> CIImage {
        let all = i.extent, H = Double(all.height)
        func soft(_ p: CIImage, _ r: Double) -> CIImage { p.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r]).cropped(to: p.extent) }
        // A blur has no detail, so it can be made small.
        let k = min(1, 180 / H), shrink = CGAffineTransform(scaleX: k, y: k), grow = CGAffineTransform(scaleX: 1 / k, y: 1 / k), r = H * k * 0.042
        let tiny = i.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k]).cropped(to: all.applying(shrink).insetBy(dx: 1, dy: 1)).clampedToExtent().cropped(to: all.applying(shrink))
        guard let rough = people(in: whole ?? i)?.transformed(by: place).cropped(to: all) else { return soft(tiny, r).clampedToExtent().transformed(by: grow).cropped(to: all) }

        // The model's outline is rough. This moves it onto the edges that are really in the picture.
        let g = min(1, 540 / H), gs = CGAffineTransform(scaleX: g, y: g)
        let guide = g < 1 ? i.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: g]) : i
        let fine = rough.transformed(by: gs).applyingFilter("CIGuidedFilter", parameters: ["inputGuideImage": guide, kCIInputRadiusKey: max(2, H * g * 0.012), "inputEpsilon": 0.0008]).cropped(to: all.applying(gs))
        let mask = Self.ramp(fine, from: 0.4, to: 0.85).clampedToExtent().transformed(by: CGAffineTransform(scaleX: 1 / g, y: 1 / g)).cropped(to: all)

        // The room without you, or your colors would glow around you: only pixels clear of the
        // outline are spread, near ones first and wider ones where those don't reach.
        let near = rough.transformed(by: shrink).clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, H * k * 0.02)]).cropped(to: tiny.extent)
        let clear = CIImage(color: .clear).cropped(to: tiny.extent)
        let behind = tiny.applyingFilter("CIBlendWithMask", parameters: [kCIInputImageKey: clear, kCIInputBackgroundImageKey: tiny, kCIInputMaskImageKey: Self.ramp(near, from: 0.05, to: 0.4)])
        var room = soft(tiny, r * 6)
        for m in [4.0, 2, 1] {
            let s = soft(behind, r * m), full = s.unpremultiplyingAlpha().settingAlphaOne(in: s.extent)
            let trust = Self.ramp(s.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]), from: 0.02, to: 0.3)
            room = full.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: room, kCIInputMaskImageKey: trust])
        }
        return i.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: room.clampedToExtent().transformed(by: grow).cropped(to: all), kCIInputMaskImageKey: mask]).cropped(to: all)
    }
}
