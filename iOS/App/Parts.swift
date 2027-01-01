import GrabCore
import SwiftUI

/// The switch for private info. Says so when this iPhone can't recognise names, rather than missing them quietly.
struct PrivateRows: View {
    @Binding var on: Bool
    let working: Bool
    @State private var names = true
    var body: some View {
        Section {
            Toggle(isOn: $on) { Label("Blur private info", systemImage: "eye.slash"); Text(names ? "Names, numbers, IDs and photos" : "Numbers, IDs and photos") }
            if working { HStack { ProgressView(); Text("Looking for private info").foregroundStyle(.secondary) } }
        } footer: { if !names { Label("People's names can't be recognized on this device yet. Check for them yourself before sharing.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
        .task { names = await Privacy.canFindNames() }
    }
}

/// One tool in the bar at the bottom of an editor.
struct ToolButton: View {
    let title: String, icon: String, on: Bool, action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
            }.foregroundStyle(on ? Color.white : .primary).frame(minWidth: 53).frame(height: 50)
                .background { if on { Capsule().fill(Color.accentColor) } }.contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
struct InkMenu: View {
    @Binding var ink: Ink
    var body: some View {
        Menu {
            Picker("Color", selection: $ink) {
                ForEach(Ink.all, id: \.1) { n, i in
                    Label { Text(n) } icon: { Image(systemName: "circle.fill").symbolRenderingMode(.palette).foregroundStyle(Color(cgColor: i.cg)) }.tag(i)
                }
            }
        } label: { Circle().fill(Color(cgColor: ink.cg)).overlay(Circle().strokeBorder(.primary.opacity(0.25))).frame(width: 26, height: 26).frame(width: 50, height: 50).contentShape(Rectangle()) }.accessibilityLabel("Color")
    }
}
/// Tools scroll sideways when they don't all fit. The color stays in sight beside them.
struct ToolBar<Content: View>: View {
    @Binding var ink: Ink
    @ViewBuilder let content: Content
    private var tools: some View { HStack(spacing: 2) { content }.padding(.horizontal, 6) }
    var body: some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                tools
                ScrollView(.horizontal) { tools }.scrollIndicators(.hidden)
            }.frame(height: 60).clipShape(.capsule).glassEffect(.regular, in: .capsule)
            InkMenu(ink: $ink).frame(width: 60, height: 60).glassEffect(.regular.interactive(), in: .circle)
        }.padding(.horizontal, 12)
    }
}

struct WatermarkRows: View {
    @AppStorage("markText") private var text = ""
    @AppStorage("markPlace") private var place = Watermark.Place.everywhere
    @AppStorage("markSize") private var size = Watermark.Size.medium
    @AppStorage("markStrength") private var strength = 0.7
    var body: some View {
        TextField("Your name, site or Confidential", text: $text).submitLabel(.done)
        Picker("Position", selection: $place) { ForEach(Watermark.Place.allCases, id: \.self) { Text($0.title).tag($0) } }
        Picker("Size", selection: $size) { ForEach(Watermark.Size.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
        LabeledContent("Strength") { Slider(value: $strength, in: 0.2...1).accessibilityLabel("Strength") }
    }
}
struct StampRows: View {
    @AppStorage("stampCorner") private var corner = Stamp.Corner.bottomRight
    @AppStorage("stampStyle") private var style = Stamp.Style.both
    var body: some View {
        Picker("Corner", selection: $corner) { ForEach(Stamp.Corner.allCases, id: \.self) { Text($0.title).tag($0) } }
        Picker("Shows", selection: $style) { ForEach(Stamp.Style.allCases, id: \.self) { Text($0.title).tag($0) } }
    }
}
/// Redraws whoever uses it when the watermark or timestamp is set up differently.
struct MarkKey: DynamicProperty {
    @AppStorage("markText") private var a = ""
    @AppStorage("markPlace") private var b = Watermark.Place.everywhere
    @AppStorage("markSize") private var c = Watermark.Size.medium
    @AppStorage("markStrength") private var d = 0.7
    @AppStorage("stampCorner") private var e = Stamp.Corner.bottomRight
    @AppStorage("stampStyle") private var f = Stamp.Style.both
    var value: String { "\(a)|\(b)|\(c)|\(d)|\(e)|\(f)" }
}
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}
struct Shared: Identifiable { let url: URL; var id: URL { url } }
