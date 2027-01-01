import SwiftUI

/// Glass washes out the system's own red and green in dark mode, so these are fixed.
extension Color {
    static let recording = Color(.sRGB, red: 1, green: 0.23, blue: 0.19), hearing = Color(.sRGB, red: 0.13, green: 0.68, blue: 0.3)
}

/// The one kind of on/off control used over the screen. Like Control Center: on is a bright
/// solid shape, off is clear glass. The word stays put; only the look changes.
struct Chip: View {
    let title: String, icon: String, offIcon: String, on: Bool
    var tint = Color.accentColor, help = ""
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: on ? icon : offIcon).foregroundStyle(on ? tint : .primary).contentTransition(.symbolEffect(.replace)).frame(width: 20)
                Text(title).foregroundStyle(on ? Color.black : .primary)
            }
            .font(.system(size: 13, weight: .semibold)).padding(.leading, 12).padding(.trailing, 16).frame(height: Self.height)
            .background { if on { Capsule().fill(.white.opacity(over ? 1 : 0.94)) } else if over { Capsule().fill(.primary.opacity(0.08)) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
        .onHover { over = $0 }
        .help(help).accessibilityLabel(title).accessibilityValue(on ? "On" : "Off")
    }
    static let height: CGFloat = 44
}
