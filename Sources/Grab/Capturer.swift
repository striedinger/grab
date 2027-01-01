import AppKit
import ScreenCaptureKit
import GrabCore

/// What the user picked. Rects are global with a top-left origin, in points.
enum Target {
    case window(id: CGWindowID, frame: CGRect, app: String?)
    case region(CGRect, display: CGDirectDisplayID)

    var frame: CGRect { switch self { case .window(_, let f, _): f; case .region(let r, _): r } }
}

struct WindowInfo { let id: CGWindowID, frame: CGRect, app: String? }

enum Capturer {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Front to back. Bounds are available without any permission, and this is fast enough to call on every hotkey.
    static func windows() -> [WindowInfo] {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 40, r.height > 40,
                  (w[kCGWindowLayer as String] as? Int) == 0 || isCheck(id), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            #if DEBUG
            // Pictures of the interface never name what else is open on this Mac.
            if ProcessInfo.processInfo.environment["GRAB_SNAP"] != nil, w[kCGWindowOwnerPID as String] as? Int32 != me { return nil }
            #endif
            if w[kCGWindowOwnerPID as String] as? Int32 == me, !ownNormalWindows().contains(id) { return nil }
            return WindowInfo(id: id, frame: r, app: w[kCGWindowOwnerName as String] as? String)
        }
    }
    /// The capture check's own window floats, so it isn't on the normal layer.
    private static func isCheck(_ id: CGWindowID) -> Bool {
        #if DEBUG
        return NSApp.windows.contains { $0.identifier?.rawValue == "check" && $0.windowNumber == Int(id) }
        #else
        return false
        #endif
    }
    /// The app's editor and library are real windows people may want to capture; its overlays are not.
    static func ownNormalWindows() -> Set<CGWindowID> {
        #if DEBUG
        // The capture check floats above everything, so nobody else's windows end up in its pictures.
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "check" }) { return [CGWindowID(w.windowNumber)] }
        #endif
        return Set(NSApp.windows.filter { $0.isVisible && ($0 is Pin || !($0 is NSPanel) && $0.level == .normal) && $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
    }
    static func frame(of id: CGWindowID) -> CGRect? {
        guard let w = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let b = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: b)
    }
    static func scale(_ display: CGDirectDisplayID) -> CGFloat {
        NSScreen.screens.first { $0.displayID == display }?.backingScaleFactor ?? 2
    }

    /// Asking macOS what is on screen takes a while, so it is asked while you are still choosing.
    @MainActor private static var ahead: (Task<SCShareableContent, Error>, Date)?
    @MainActor static func prepare() {
        ahead = (Task { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }, Date())
    }
    /// Used once, and only if it is recent and still knows the window.
    @MainActor private static func content(for t: Target) async throws -> SCShareableContent {
        let a = ahead; ahead = nil
        if let a, Date().timeIntervalSince(a.1) < 20, let c = try? await a.0.value {
            switch t {
            case .window(let id, let f, _): if let w = c.windows.first(where: { $0.windowID == id }), w.frame == f { return c }
            case .region(_, let d): if c.displays.contains(where: { $0.displayID == d }), ownNormalWindows().isSubset(of: c.windows.map(\.windowID)) { return c }
            }
        }
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// `alsoShow` lists overlay windows that should appear in the capture, such as the camera bubble.
    static func filter(for t: Target, alsoShow: Set<CGWindowID> = []) async throws -> (SCContentFilter, SCStreamConfiguration) {
        var content = try await content(for: t)
        // A window that was only just opened may not be listed yet, and would be left out.
        for _ in 0..<20 where !alsoShow.isSubset(of: content.windows.map(\.windowID)) {
            try await Task.sleep(for: .milliseconds(25))
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        let c = SCStreamConfiguration()
        c.captureResolution = .best
        c.colorSpaceName = CGColorSpace.sRGB
        switch t {
        case .window(let id, _, _):
            guard let w = content.windows.first(where: { $0.windowID == id }) else { throw MovieError("That window is no longer open.") }
            let f = SCContentFilter(desktopIndependentWindow: w)
            (c.width, c.height) = Geometry.pixelSize(points: f.contentRect.size, scale: CGFloat(f.pointPixelScale), maxEdge: 16_000)
            c.ignoreShadowsSingleWindow = true
            return (f, c)
        case .region(let r, let id):
            guard let d = content.displays.first(where: { $0.displayID == id }) else { throw MovieError("That display is no longer connected.") }
            let me = ProcessInfo.processInfo.processIdentifier
            let mine = content.applications.filter { $0.processID == me }
            let keep = await MainActor.run { ownNormalWindows() }.union(alsoShow)
            let f = SCContentFilter(display: d, excludingApplications: mine, exceptingWindows: content.windows.filter { keep.contains($0.windowID) })
            c.sourceRect = r.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY)
            (c.width, c.height) = Geometry.pixelSize(points: r.size, scale: CGFloat(f.pointPixelScale), maxEdge: 16_000)
            return (f, c)
        }
    }

    static func image(_ t: Target) async throws -> CGImage {
        let (f, c) = try await filter(for: t)
        c.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: f, configuration: c)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}
