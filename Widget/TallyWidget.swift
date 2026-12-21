import SwiftUI
import WidgetKit

@main
struct TallyWidgetBundle: WidgetBundle {
    init() { TallyFont.register() }
    var body: some Widget { TallyWidget() }
}

struct TallyEntry: TimelineEntry {
    let date: Date
    let snapshot: Snapshot?
}

/// Reads the snapshot the app writes to the shared container. Entries every 5 minutes
/// keep pace and reset times moving between the app's reload pushes.
struct TallyProvider: TimelineProvider {
    func placeholder(in context: Context) -> TallyEntry {
        TallyEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (TallyEntry) -> Void) {
        completion(TallyEntry(date: Date(), snapshot: SnapshotStore.load() ?? .sample))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TallyEntry>) -> Void) {
        let snapshot = SnapshotStore.load()
        let now = Date()
        let entries = (0..<6).map { TallyEntry(date: now.addingTimeInterval(Double($0) * 300), snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(1800))))
    }
}

struct TallyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TallyWidget", provider: TallyProvider()) { entry in
            TallyWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
        }
        .configurationDisplayName("Tally")
        .description("What your AI coding tools would cost at API prices, day by day, and your limits.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct TallyWidgetView: View {
    let entry: TallyEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let s = entry.snapshot?.rolled(to: entry.date) {
            switch family {
            case .systemSmall: SmallWidgetView(snapshot: s, now: entry.date)
            case .systemMedium: MediumWidgetView(snapshot: s, now: entry.date)
            default: LargeWidgetView(snapshot: s, now: entry.date)
            }
        } else {
            EmptyWidgetView()
        }
    }
}
