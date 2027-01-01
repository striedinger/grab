import SwiftUI
import WidgetKit

@main struct Controls: WidgetBundle { var body: some Widget { RecordControl() } }

struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.github.striedinger.Grab.record") {
            ControlWidgetButton(action: RecordIntent()) { Label("Record Screen", systemImage: "record.circle") }
        }.displayName("Record Screen").description("Opens Grab, ready to record.")
    }
}
