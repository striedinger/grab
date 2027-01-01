import AppKit
import GrabCore
import SwiftUI
import Translation

final class AnnotateModel: ObservableObject {
    /// What annotations are drawn on: the original, or a copy with private parts hidden.
    @Published private(set) var base: CGImage
    let original: CGImage
    /// Before translating: the original, or the one with private parts hidden.
    private var plain: CGImage
    private var hiddenBase: CGImage?
    @Published private(set) var checking = false
    @Published var privacy = false { didSet { if privacy != oldValue { applyPrivacy() } } }
    @Published var watermark = false { didSet { redraw() } }
    @Published var stamped = false { didSet { redraw() } }
    /// When it was taken.
    let date: Date
    var stamp: Stamp? { stamped ? Settings.stamp(at: date) : nil }
    @Published var tool: Annotation.Tool? = .arrow   // nil is crop
    @Published var items: [Annotation] = []
    @Published var crop: CGRect?
    var redraw: () -> Void = {}
    /// How it was opened, to know whether there is anything to keep.
    private var opened = ImageEdits()
    /// Set when the changes went into a new capture instead.
    var leaveAsIs = false
    var edits: ImageEdits {
        var e = ImageEdits()
        e.marks = items; e.crop = crop; e.isPrivate = privacy; e.watermark = watermark; e.stamp = stamped; e.language = language
        return e
    }
    var isChanged: Bool { !leaveAsIs && edits != opened }
    func begin(_ marks: [Annotation], _ c: CGRect?, _ l: String?) { items = marks; crop = c; language = l; opened = edits }
    var onCopy: (CGImage) -> Void = { _ in }, onSave: (CGImage) -> Void = { _ in }, onPin: (CGImage) -> Void = { _ in }
    init(base: CGImage, privacy: Bool, watermark: Bool, stamped: Bool, date: Date) {
        self.date = date; self.stamped = stamped; self.base = base; original = base; plain = base; self.watermark = watermark; self.privacy = privacy
        if privacy { applyPrivacy() }   // property observers don't run in init
    }
    private func applyPrivacy() {
        guard privacy else { use(original); return }
        if let h = hiddenBase { use(h); return }
        guard !checking else { return }
        checking = true
        let i = original
        Task { @MainActor in
            let out = await Task.detached(priority: .userInitiated) { (try? Privacy.scan(i)).flatMap { Privacy.hide($0, in: i) } }.value
            checking = false; hiddenBase = out
            if out == nil { privacy = false; fail("Couldn't check for private info, so Blur is off") } else if privacy { use(out!) }
        }
    }
    // MARK: Translation

    /// Nil is as it was.
    @Published var language: String? { didSet { if language != oldValue { translate() } } }
    @Published private(set) var translating = false
    @Published private(set) var note: String?
    /// Set when macOS should start; it asks first if a language has to be downloaded.
    @Published private(set) var request: TranslationSession.Configuration?
    private var blocks: [Translator.Block] = [], done: [String: CGImage] = [:]

    private func use(_ i: CGImage) {
        if i !== plain { plain = i; done = [:]; blocks = [] }
        base = plain; redraw()
        if language != nil { translate() }
    }
    private func translate() {
        note = nil
        guard let l = language else { translating = false; base = plain; redraw(); return }
        if let d = done[l] { translating = false; base = d; redraw(); return }
        translating = true
        let i = plain
        Task { @MainActor in
            if blocks.isEmpty { let b = Translator.blocks((try? await TextScanner.scan(i)) ?? []); if i === plain { blocks = b } }
            guard i === plain, language == l else { return }
            let from = Translator.language(of: blocks.map(\.text)), to = Locale.Language(identifier: l)
            if blocks.isEmpty { fail("There is no text to translate"); return }
            if let from, from.languageCode == to.languageCode, from.script == to.script { fail("This is already in \(Translator.name(to))"); return }
            let next = TranslationSession.Configuration(source: from, target: to)
            if request == next { request?.invalidate() } else { request = next }
        }
    }
    private func fail(_ s: String) {
        translating = false; if language != nil { language = nil }; note = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.note == s { self?.note = nil } }
    }
    @MainActor func translate(with s: TranslationSession) async {
        guard let l = language, translating else { return }
        let i = plain, b = blocks
        do {
            let t = try await Translator.translate(b.map(\.text), with: s)
            let out = await Task.detached(priority: .userInitiated) { Translator.render(i, b, t) }.value
            guard i === plain, language == l else { return }
            translating = false
            if let out { done[l] = out; base = out; redraw() } else { fail("Couldn't translate this") }
        } catch { if i === plain, language == l { log.error("translation: \(error)"); fail(TranslationTrouble.words(error, to: l)) } }
    }

    func undo() {
        if crop != nil, tool == nil { crop = nil } else if !items.isEmpty { items.removeLast() } else { crop = nil }
        redraw()
    }
    /// Everything done to it, once blurring and translating are ready. Nil if it should be blurred but couldn't be.
    @MainActor func result() async -> CGImage? {
        let hide = privacy
        while checking || translating { try? await Task.sleep(for: .milliseconds(30)) }
        return hide && hiddenBase == nil ? nil : output()
    }
    private func output() -> CGImage { items.isEmpty && crop == nil && !watermark && !stamped ? base : Annotation.render(base, items, crop: crop, mark: watermark ? Settings.mark : nil, stamp: stamp) ?? base }
}

final class AnnotateCanvas: NSView, NSTextFieldDelegate {
    let m: AnnotateModel
    private var current: Annotation?, cropStart: CGPoint?, scaled: CGImage?, scaledFrom: CGImage?, field: NSTextField?, fieldInk = Ink.red, fieldAt = CGPoint.zero
    /// How far a very tall picture is scrolled, in points.
    private var scrolled: CGFloat = 0

    init(_ m: AnnotateModel) { self.m = m; super.init(frame: .zero); m.redraw = { [weak self] in self?.needsDisplay = true } }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var imageRect: CGRect {
        let w = CGFloat(m.base.width), h = CGFloat(m.base.height)
        // Ends above the tools, so the bottom corners can always be seen.
        let b = CGRect(x: 16, y: 16, width: max(1, bounds.width - 32), height: max(1, bounds.height - 32 - Self.tools))
        let natural = 1 / (window?.backingScaleFactor ?? 2)
        // A long page would be a sliver if all of it had to fit, so it scrolls instead.
        if isTall {
            let k = max(0.01, min(b.width / w, natural))
            return CGRect(x: bounds.midX - w * k / 2, y: h * k < b.height ? b.midY - h * k / 2 : b.minY - min(scrolled, h * k - b.height), width: w * k, height: h * k)
        }
        let k = max(0.01, min(b.width / w, b.height / h, natural))
        return CGRect(x: bounds.midX - w * k / 2, y: b.midY - h * k / 2, width: w * k, height: h * k)
    }
    private static let tools: CGFloat = 72
    private var isTall: Bool { m.base.height > m.base.width * 5 / 2 }
    override func scrollWheel(with e: NSEvent) {
        guard isTall, field == nil else { return }
        scrolled = max(0, min(max(0, imageRect.height - bounds.height + 32 + Self.tools), scrolled - e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 12)))
        needsDisplay = true
    }
    private func toImage(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil), r = imageRect, k = CGFloat(m.base.width) / r.width
        return CGPoint(x: min(max((p.x - r.minX) * k, 0), CGFloat(m.base.width)), y: min(max((p.y - r.minY) * k, 0), CGFloat(m.base.height)))
    }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = imageRect, k = r.width / CGFloat(m.base.width), px = window?.backingScaleFactor ?? 2
        // Resample once per size, so drawing over a large capture stays instant.
        let w = max(1, Int(r.width * px)), h = max(1, Int(r.height * px))
        if scaled?.width != w || scaled?.height != h || scaledFrom !== m.base {
            scaledFrom = m.base
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            c?.interpolationQuality = .high
            c?.draw(m.base, in: CGRect(x: 0, y: 0, width: w, height: h))
            scaled = c?.makeImage()
        }
        if let s = scaled { Annotation.drawUpright(s, in: r, ctx) }
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.minY); ctx.scaleBy(x: k, y: k)
        (m.items + (current.map { [$0] } ?? [])).forEach { $0.draw(in: ctx, base: m.base) }
        if m.watermark || m.stamped {
            // Where it will land: the corner of the crop, when there is one.
            let c = m.crop?.integral ?? CGRect(x: 0, y: 0, width: m.base.width, height: m.base.height)
            ctx.saveGState(); ctx.clip(to: c); ctx.translateBy(x: c.minX, y: c.minY)
            if m.watermark { Settings.mark?.draw(in: ctx, size: c.size, beside: m.stamp) }
            m.stamp?.draw(in: ctx, size: c.size); ctx.restoreGState()
        }
        if let c = m.crop {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
            ctx.addRect(CGRect(x: 0, y: 0, width: m.base.width, height: m.base.height)); ctx.addRect(c); ctx.fillPath(using: .evenOdd)
        }
        ctx.restoreGState()
        // White pictures on a white window would have no edge.
        ctx.setStrokeColor(NSColor.separatorColor.cgColor); ctx.setLineWidth(1); ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))
    }

    override func mouseDown(with e: NSEvent) {
        commitText()
        window?.makeFirstResponder(self)
        let p = toImage(e)
        guard let t = m.tool else { cropStart = p; return }
        if t == .text { beginText(at: p, view: convert(e.locationInWindow, from: nil)); return }
        // Numbers go up with every click; drag before letting go to place one exactly.
        current = Annotation(tool: t, points: [p, p], text: t == .step ? "\(m.items.filter { $0.tool == .step }.count + 1)" : "", color: t == .highlight ? Settings.highlightInk : Settings.ink)
        needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        let p = toImage(e)
        if let s = cropStart { m.crop = Geometry.rect(from: s, to: p) }
        if current?.tool == .pen { current!.points.append(p) } else { current?.points[1] = p }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        if cropStart != nil { cropStart = nil; if let c = m.crop, c.width < 8 || c.height < 8 { m.crop = nil } }
        if let c = current, c.tool == .pen || c.tool == .step || c.rect.width > 3 || c.rect.height > 3 { m.items.append(c) }
        current = nil; needsDisplay = true
    }

    private func beginText(at p: CGPoint, view v: CGPoint) {
        let k = imageRect.width / CGFloat(m.base.width)
        let f = NSTextField(frame: CGRect(x: v.x - 2, y: v.y, width: max(120, imageRect.maxX - v.x), height: 10))
        f.font = Annotation.font(Annotation.unit(for: CGSize(width: m.base.width, height: m.base.height)) * k)
        fieldInk = Settings.ink; f.textColor = NSColor(cgColor: fieldInk.cg); f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
        f.delegate = self; f.placeholderString = "Text"
        f.frame.size.height = f.intrinsicContentSize.height
        addSubview(f); window?.makeFirstResponder(f)
        field = f; fieldAt = p
    }
    func commitText() {
        guard let f = field else { return }
        field = nil
        if !f.stringValue.isEmpty { m.items.append(Annotation(tool: .text, points: [fieldAt], text: f.stringValue, color: fieldInk)) }
        f.removeFromSuperview(); needsDisplay = true
    }
    func controlTextDidEndEditing(_ n: Notification) { commitText(); window?.makeFirstResponder(self) }

    private func hand(_ to: @escaping (CGImage) -> Void) {
        commitText()
        Task { @MainActor in if let i = await m.result() { to(i) } }
    }
    @objc func copy(_ sender: Any?) { hand { [m] in m.onCopy($0) } }
    func pin() { hand { [m] in m.onPin($0) } }
    @objc func undo(_ sender: Any?) { m.undo() }
    @objc func saveDocument(_ sender: Any?) { hand { [m] in m.onSave($0) } }
    override func keyDown(with e: NSEvent) {
        let keys: [String: Annotation.Tool] = ["a": .arrow, "b": .box, "h": .highlight, "p": .pen, "t": .text, "u": .blur, "r": .redact, "n": .step]
        if let t = keys[e.charactersIgnoringModifiers ?? ""] { m.tool = t } else if e.charactersIgnoringModifiers == "c" { m.tool = nil } else { super.keyDown(with: e) }
    }
}

struct AnnotateView: View {
    @ObservedObject var m: AnnotateModel
    let canvas: AnnotateCanvas
    @State private var options = false
    struct Host: NSViewRepresentable {
        let v: AnnotateCanvas
        func makeNSView(context: Context) -> AnnotateCanvas { v }
        func updateNSView(_ v: AnnotateCanvas, context: Context) {}
    }
    /// Marks, then what hides things, then crop.
    static let groups: [[(Annotation.Tool?, String, String, String)]] = [
        [(.arrow, "arrow.up.right", "Arrow", "Drag to point at something"), (.box, "rectangle", "Box", "Drag around something"), (.text, "textformat", "Text", "Click and type"),
         (.step, "1.circle.fill", "Steps", "Each click adds the next number"), (.highlight, "highlighter", "Highlight", "Drag over text"), (.pen, "scribble", "Draw", "Draw freely")],
        [(.blur, "eye.slash", "Blur", "Drag over something to blur it"), (.redact, "rectangle.fill", "Black Out", "Drag over something to cover it in solid black")],
        [(nil, "crop", "Crop", "Drag over the part to keep")]]
    @State private var choosing = false
    @AppStorage("ink") private var rgb = Ink.red.rgb
    @AppStorage("highlightInk") private var highlight = Ink.marker.rgb
    /// Blur, Black Out and Crop have no color.
    private var colored: Bool { m.tool != nil && m.tool != .blur && m.tool != .redact }

    var body: some View {
        Host(v: canvas).ignoresSafeArea(edges: .bottom)
            .background(Color(nsColor: .windowBackgroundColor))
            .safeAreaInset(edge: .bottom, spacing: 0) { tools.padding(.bottom, 16).padding(.top, 8) }
            .overlay(alignment: .top) {
                if m.checking || m.translating || m.note != nil {
                    HStack(spacing: 8) { if m.checking || m.translating { ProgressView().controlSize(.small) }; Text(m.checking ? "Blurring private info…" : m.translating ? "Translating…" : m.note ?? "").font(.callout) }
                        .padding(.horizontal, 14).frame(height: 34).glassEffect(.regular, in: .capsule).padding(.top, 14)
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { m.undo() }.disabled(m.items.isEmpty && m.crop == nil)
                }
                ToolbarItemGroup {
                    Toggle("Blur Private", systemImage: "eye.slash", isOn: $m.privacy).labelStyle(.titleAndIcon).help("Blur names, numbers, IDs and photos").disabled(m.checking)
                    Toggle("Watermark", systemImage: "signature", isOn: $m.watermark).labelStyle(.titleAndIcon).help("Add your watermark")
                    Toggle("Timestamp", systemImage: "clock", isOn: $m.stamped).labelStyle(.titleAndIcon).help("Add when it was taken")
                    Menu { Picker("Translate to", selection: $m.language) { LanguageChoices(none: "Original") }.pickerStyle(.inline) } label: {
                        Label(m.language.map { Translator.name(Locale.Language(identifier: $0)) } ?? "Translate", systemImage: "translate").labelStyle(.titleAndIcon)
                    }.help("Show the text in another language")
                    if m.watermark || m.stamped {
                        Button("Options", systemImage: "slider.horizontal.3") { options.toggle() }.help("Change how they look")
                            .popover(isPresented: $options, arrowEdge: .bottom) { Form {
                                if m.stamped { Section("Timestamp") { StampOptions() } }
                                if m.watermark { Section("Watermark") { WatermarkOptions() } }
                            }.formStyle(.grouped).frame(width: 380, height: (m.stamped ? 170 : 0) + (m.watermark ? 340 : 0)) }
                    }
                }
                ToolbarSpacer(.fixed)
                ToolbarItem { Menu("More", systemImage: "ellipsis") { Button("Pin to Screen", systemImage: "pin") { canvas.pin() }; Button("Save as New Capture", systemImage: "plus.square.on.square") { canvas.saveDocument(nil) } }.menuIndicator(.hidden) }
                ToolbarSpacer(.fixed)
                ToolbarItem(placement: .confirmationAction) { Button("Copy") { canvas.copy(nil) }.buttonStyle(.glassProminent).disabled(m.checking || m.translating) }
            }
            .frame(minWidth: 960, minHeight: 380)
            .onReceive(Settings.markChanges) { m.redraw() }
            .task { await Languages.shared.load() }
            .translationTask(m.request) { s in await m.translate(with: s) }
    }
    private var tools: some View {
        HStack(spacing: 0) {
            if choosing {
                InkChoices(rgb: m.tool == .highlight ? $highlight : $rgb, height: 46, custom: true) { choosing = false }
            } else {
                ForEach(Self.groups.indices, id: \.self) { g in
                    if g > 0 { Divider().frame(height: 26).padding(.horizontal, 5) }
                    ForEach(Self.groups[g], id: \.2) { t, icon, name, help in
                        Button { m.tool = t } label: { symbol(icon, name, on: m.tool == t) }.buttonStyle(.plain).help(help).accessibilityLabel(name).accessibilityAddTraits(m.tool == t ? .isSelected : [])
                    }
                }
                Divider().frame(height: 26).padding(.horizontal, 5)
                InkDot(ink: Ink(m.tool == .highlight ? highlight : rgb), size: 46) { choosing = true }.disabled(!colored).opacity(colored ? 1 : 0.3)
            }
        }.padding(5).glassEffect(.regular.interactive(), in: .capsule).animation(.snappy(duration: 0.18), value: choosing)
            .onChange(of: m.tool) { choosing = false }
    }
    private func symbol(_ n: String, _ name: String, on: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: n).font(.system(size: 16, weight: .medium)).frame(height: 19)
            Text(name).font(.system(size: 10, weight: .medium))
        }.foregroundStyle(on ? Color.white : .primary).frame(width: 62, height: 46)
            .background(on ? Color.accentColor : .clear, in: .capsule).contentShape(Capsule())
    }
}
