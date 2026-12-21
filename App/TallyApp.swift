import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in Engine.shared.start() }
    }
}

struct TallyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var engine = Engine.shared

    var body: some Scene {
        MenuBarExtra {
            DashboardView().environmentObject(engine)
        } label: {
            MenuBarLabel(snapshot: engine.snapshot, tab: engine.tab)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The Tally mark beside "Weekly" over the percent used, or today's spend when there's no limit reading.
/// With several tools it follows the popover's tab, and names the tool instead.
struct MenuBarLabel: View {
    let snapshot: Snapshot?
    let tab: Tool?

    var body: some View {
        let badge = MenuBarBadge(snapshot: snapshot, tab: tab, now: Date())
        if let image = badge.image() {
            Image(nsImage: image).accessibilityLabel(badge.spoken)
        } else {
            Image(systemName: "chart.bar.fill")
        }
    }
}

/// Drawn to a template image: a status item label only keeps one image and one line of text,
/// so the two-line stack has to arrive as a picture. Template lets the menu bar tint it.
struct MenuBarBadge: View {
    let caption: String?
    let value: String?

    init(snapshot: Snapshot?, tab: Tool? = nil, now: Date) {
        if let all = snapshot?.rolled(to: now) {
            let shown = all.view(tab)
            if let week = shown.weekLimit(at: now) {
                (caption, value) = (all.tabs.isEmpty ? "Weekly" : week.tool.name, Fmt.percent(week.used(at: now)))
            } else {
                let tool = all.tabs.first { $0.tool == tab }?.tool
                (caption, value) = (tool?.name ?? "Today", Fmt.moneyShort(shown.today.cost))
            }
        } else {
            (caption, value) = (nil, nil)
        }
    }

    var spoken: String { [caption, value].compactMap { $0 }.joined(separator: " ") }

    var body: some View {
        HStack(spacing: 4) {
            TallyMark().frame(width: 16, height: 16)
            if let caption, let value {
                VStack(alignment: .leading, spacing: -2) {
                    Text(caption).font(.system(size: 9, weight: .medium))
                    Text(value).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
            }
        }
        .foregroundStyle(.black)
        .fixedSize()
        // Status items are 22 pt; the stack's overflow is only the space above "Weekly" and below the digits.
        .frame(height: NSStatusBar.system.thickness)
    }

    @MainActor
    func image() -> NSImage? {
        let renderer = ImageRenderer(content: self)
        // At least 2x: NSScreen.main can be a 1x external display while the menu bar is also on a Retina one.
        renderer.scale = max(2, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2)
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = true
        return image
    }
}
