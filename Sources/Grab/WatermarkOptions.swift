import AppKit
import Combine
import GrabCore
import SwiftUI
import UniformTypeIdentifiers

/// One watermark for the whole app, set up wherever it is used. Rows for a Form.
struct WatermarkOptions: View {
    @AppStorage("markText") private var text = ""
    @AppStorage("markPlace") private var place = Watermark.Place.everywhere
    @AppStorage("markSize") private var size = Watermark.Size.medium
    @AppStorage("markStrength") private var strength = 0.7
    @AppStorage("markDate") private var date = false
    @AppStorage("markLogo") private var logo: Data?
    var body: some View {
        TextField("Text", text: $text, prompt: Text("Your name, site or Confidential"))
        LabeledContent("Logo") {
            HStack {
                if let l = logo, let i = NSImage(data: l) {
                    Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 60, maxHeight: 22)
                    Button("Remove") { logo = nil }
                } else { Button("Choose…") { choose() } }
            }
        }
        Toggle("Add today's date", isOn: $date)
        Picker("Position", selection: $place) { ForEach(Watermark.Place.allCases, id: \.self) { Text($0.title).tag($0) } }
        Picker("Size", selection: $size) { ForEach(Watermark.Size.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
        Slider(value: $strength, in: 0.2...1) { Text("Strength") }
    }
    /// Stored small: it is only ever drawn as a small mark.
    private func choose() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]
        guard p.runModal() == .OK, let u = p.url, let s = CGImageSourceCreateWithURL(u as CFURL, nil),
              let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
              let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { return }
        logo = d
    }
}

/// One timestamp for the whole app: which corner, and what it says. Rows for a Form.
struct StampOptions: View {
    @AppStorage("stampCorner") private var corner = Stamp.Corner.bottomRight
    @AppStorage("stampStyle") private var style = Stamp.Style.both
    var body: some View {
        LabeledContent("Corner") { CornerPicker(corner: $corner) }
        Picker("Shows", selection: $style) { ForEach(Stamp.Style.allCases, id: \.self) { Text($0.title).tag($0) } }
    }
}

/// A small picture of the capture: click the corner you want.
struct CornerPicker: View {
    @Binding var corner: Stamp.Corner
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) { spot(.topLeft); spot(.topRight) }
            HStack(spacing: 0) { spot(.bottomLeft); spot(.bottomRight) }
        }.background(.quaternary, in: .rect(cornerRadius: 9, style: .continuous))
            .animation(.snappy(duration: 0.18), value: corner)
    }
    private func spot(_ c: Stamp.Corner) -> some View {
        Button { corner = c } label: {
            Capsule().fill(corner == c ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)).frame(width: corner == c ? 24 : 14, height: 7).padding(6)
                .frame(width: 46, height: 29, alignment: Alignment(horizontal: c.isLeft ? .leading : .trailing, vertical: c.isTop ? .top : .bottom)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(c.title).accessibilityLabel(c.title).accessibilityAddTraits(corner == c ? .isSelected : [])
    }
}

/// Shows the watermark on a stand-in capture, half light and half dark.
struct WatermarkPreview: View {
    @State private var image = Self.make()
    var body: some View {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(.rect(cornerRadius: 10, style: .continuous))
            .onReceive(Settings.markChanges) { image = Self.make() }.accessibilityLabel("Watermark preview")
    }
    private static func make() -> NSImage {
        NSImage(size: CGSize(width: 800, height: 420), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setFillColor(CGColor(gray: 0.95, alpha: 1)); c.fill(r)
            c.setFillColor(CGColor(srgbRed: 0.16, green: 0.2, blue: 0.3, alpha: 1)); c.fill(CGRect(x: 400, y: 0, width: 400, height: 420))
            for i in 0..<5 {
                c.setFillColor(CGColor(gray: 0.82, alpha: 1)); c.fill(CGRect(x: 50, y: 60 + i * 52, width: 230 - (i % 3) * 40, height: 16))
                c.setFillColor(CGColor(gray: 1, alpha: 0.16)); c.fill(CGRect(x: 450, y: 60 + i * 52, width: 250 - (i % 2) * 70, height: 16))
            }
            Settings.mark?.draw(in: c, size: r.size)
            return true
        }
    }
}
