import AppKit
import Carbon.HIToolbox
import Combine
import ImageIO
import GrabCore

enum Settings {
    private static let d = UserDefaults.standard
    static func registerDefaults() {
        d.register(defaults: ["mic": true, "keyCode": kVK_ANSI_2, "keyMods": cmdKey | shiftKey, "autoName": true, "ink": Ink.red.rgb, "highlightInk": Ink.marker.rgb, "cleanVoice": true, "markText": NSFullUserName(), "markStrength": 0.7])
    }
    static var mic: Bool { get { d.bool(forKey: "mic") } set { d.set(newValue, forKey: "mic") } }
    static var systemAudio: Bool { get { d.bool(forKey: "systemAudio") } set { d.set(newValue, forKey: "systemAudio") } }
    static var camera: Bool { get { d.bool(forKey: "camera") } set { d.set(newValue, forKey: "camera") } }
    static var cameraShape: CameraBubble.Shape { get { d.string(forKey: "cameraShape").flatMap(CameraBubble.Shape.init) ?? .circle } set { d.set(newValue.rawValue, forKey: "cameraShape") } }
    static var cameraSize: CameraBubble.Size { get { d.string(forKey: "cameraSize").flatMap(CameraBubble.Size.init) ?? .medium } set { d.set(newValue.rawValue, forKey: "cameraSize") } }
    static var cameraRoom: Bool { get { d.bool(forKey: "cameraRoom") } set { d.set(newValue, forKey: "cameraRoom") } }
    /// Shortcuts are shown in new recordings.
    static var keys: Bool { get { d.bool(forKey: "showKeys") } set { d.set(newValue, forKey: "showKeys") } }
    static var cleanVoice: Bool { d.bool(forKey: "cleanVoice") }
    static var privacy: Bool { get { d.bool(forKey: "privacy") } set { d.set(newValue, forKey: "privacy") } }
    /// The color new marks get. The highlighter has its own, as good ones for it differ.
    static var ink: Ink { get { Ink(d.integer(forKey: "ink")) } set { d.set(newValue.rgb, forKey: "ink") } }
    static var highlightInk: Ink { Ink(d.integer(forKey: "highlightInk")) }
    /// Whether new captures get the watermark; each editor can still switch it.
    static var watermark: Bool { get { d.bool(forKey: "watermark") } set { d.set(newValue, forKey: "watermark") } }
    /// Whether new captures get the date and time; each editor can still switch it.
    static var stamped: Bool { get { d.bool(forKey: "stamp") } set { d.set(newValue, forKey: "stamp") } }
    static func stamp(at t: Date = Date()) -> Stamp {
        Stamp(corner: d.string(forKey: "stampCorner").flatMap(Stamp.Corner.init) ?? .bottomRight, style: d.string(forKey: "stampStyle").flatMap(Stamp.Style.init) ?? .both, date: t)
    }
    static var logo: Data? { get { d.data(forKey: "markLogo") } set { d.set(newValue, forKey: "markLogo") } }
    static var mark: Watermark? {
        let image = logo.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        var words = d.string(forKey: "markText") ?? ""
        if d.bool(forKey: "markDate") { words += (words.isEmpty ? "" : "  ·  ") + Date().formatted(date: .abbreviated, time: .omitted) }
        return Watermark(text: words, logo: image, place: d.string(forKey: "markPlace").flatMap(Watermark.Place.init) ?? .everywhere,
                         size: d.string(forKey: "markSize").flatMap(Watermark.Size.init) ?? .medium, strength: d.double(forKey: "markStrength"))
    }
    /// Fires when the watermark's or timestamp's look changed, a moment after the last change.
    static var markChanges: AnyPublisher<Void, Never> {
        func look() -> [String] { ["markText", "markPlace", "markSize", "markStrength", "markDate", "stampCorner", "stampStyle"].map { "\(d.object(forKey: $0) ?? "")" } + ["\(logo?.hashValue ?? 0)"] }
        return NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)
            .map { _ in look() }.prepend(look()).removeDuplicates().dropFirst().map { _ in }.debounce(for: .milliseconds(60), scheduler: DispatchQueue.main).eraseToAnyPublisher()
    }
    /// macOS shows its own question about the screen once; the welcome window appears until it has been seen.
    static var askedForScreen: Bool { get { d.bool(forKey: "askedForScreen") } set { d.set(newValue, forKey: "askedForScreen") } }
    static var welcomed: Bool { get { d.bool(forKey: "welcomed") } set { d.set(newValue, forKey: "welcomed") } }
    static var h264: Bool { get { d.bool(forKey: "h264") } set { d.set(newValue, forKey: "h264") } }
    static var fps60: Bool { get { d.bool(forKey: "fps60") } set { d.set(newValue, forKey: "fps60") } }
    static var fps: Int { fps60 ? 60 : 30 }
    static var autoName: Bool { get { d.bool(forKey: "autoName") } set { d.set(newValue, forKey: "autoName") } }
    static var speechLocale: String? { get { d.string(forKey: "speechLocale").flatMap { $0.isEmpty ? nil : $0 } } set { d.set(newValue, forKey: "speechLocale") } }
    static var locale: Locale { speechLocale.map(Locale.init(identifier:)) ?? .current }
    static var keyCode: Int { get { d.integer(forKey: "keyCode") } set { d.set(newValue, forKey: "keyCode") } }
    static var keyMods: Int { get { d.integer(forKey: "keyMods") } set { d.set(newValue, forKey: "keyMods") } }
}
