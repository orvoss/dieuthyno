import DieuthynoCore
import SwiftUI
import WidgetKit

struct FotMobWidget: Widget {
    let kind: String = FotMobWidgetConstants.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: FotMobWidgetTimelineProvider()) { entry in
            FotMobWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("FotMob")
        .description("Live score, last result, and next fixture for your club.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct DieuthynoFotMobWidgetBundle: WidgetBundle {
    var body: some Widget {
        FotMobWidget()
    }
}
