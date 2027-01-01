import GrabCore
import SwiftUI

/// Shows the color in use; a click opens the choices in the same row.
struct InkDot: View {
    let ink: Ink, size: CGFloat, open: () -> Void
    var body: some View {
        Button(action: open) {
            Circle().fill(Color(cgColor: ink.cg)).overlay(Circle().strokeBorder(.white, lineWidth: 2)).overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
                .frame(width: 22, height: 22).frame(width: 42, height: size).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Color").accessibilityLabel("Color").accessibilityValue(Ink.all.first { $0.1 == ink }?.0 ?? "Custom")
    }
}

/// One click picks and goes back to the tools.
struct InkChoices: View {
    @Binding var rgb: Int
    let height: CGFloat, custom: Bool, done: () -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Ink.all, id: \.0) { name, ink in
                Button { rgb = ink.rgb; done() } label: {
                    Circle().fill(Color(cgColor: ink.cg)).overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5)).frame(width: 22, height: 22).padding(3)
                        .overlay { if rgb == ink.rgb { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                        .frame(width: 32, height: height).contentShape(Rectangle())
                }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(rgb == ink.rgb ? .isSelected : [])
            }
            if custom {
                ColorPicker("Other color", selection: Binding(get: { Color(cgColor: Ink(rgb).cg) }, set: { c in
                    if let n = NSColor(c).usingColorSpace(.sRGB) { rgb = Int((n.redComponent * 255).rounded()) << 16 | Int((n.greenComponent * 255).rounded()) << 8 | Int((n.blueComponent * 255).rounded()) }
                }), supportsOpacity: false).labelsHidden().help("Any other color").padding(.horizontal, 8)
            }
            Button(action: done) { Image(systemName: "chevron.backward").font(.system(size: 13, weight: .semibold)).frame(width: 34, height: height).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Back to the tools").accessibilityLabel("Back to the tools")
        }.padding(.horizontal, 6)
    }
}
