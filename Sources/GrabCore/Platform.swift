// What differs between the Mac and the iPhone, in one place.
#if canImport(AppKit)
@_exported import AppKit
public typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
extension NSColor { static func from(_ c: CGColor) -> NSColor { NSColor(cgColor: c) ?? .black } }
#else
@_exported import UIKit
public typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
extension UIColor { static func from(_ c: CGColor) -> UIColor { UIColor(cgColor: c) } }
#endif

import Vision

/// Text drawn inside goes to `ctx`, which has a top-left origin.
func drawingText(in ctx: CGContext, _ draw: () -> Void) {
    #if canImport(AppKit)
    NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    draw()
    #else
    UIGraphicsPushContext(ctx); defer { UIGraphicsPopContext() }
    draw()
    #endif
}

extension VNRequest {
    /// The Simulator has no Neural Engine and fails unless told to use the processor.
    var ready: VNRequest {
        #if targetEnvironment(simulator)
        if let all = try? supportedComputeStageDevices {
            for (stage, devices) in all { if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { setComputeDevice(cpu, for: stage) } }
        }
        #endif
        return self
    }
}

extension FileManager {
    /// To the Trash on the Mac. The iPhone has none for an app's own files, so there they are deleted.
    func discard(_ u: URL) throws {
        #if canImport(AppKit)
        try trashItem(at: u, resultingItemURL: nil)
        #else
        try removeItem(at: u)
        #endif
    }
}

extension CGContext {
    /// Shadows ignore how much a picture is scaled down for a preview. Their size times this looks the same everywhere.
    var shadowScale: CGFloat { let m = ctm; return sqrt(abs(m.a * m.d - m.b * m.c)) }
}
