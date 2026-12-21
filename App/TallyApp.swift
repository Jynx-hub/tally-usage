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
            MenuBarLabel(snapshot: engine.snapshot)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The Tally mark beside "Weekly" over the percent used, or today's spend when there's no limit reading.
struct MenuBarLabel: View {
    let snapshot: Snapshot?

    var body: some View {
        let badge = MenuBarBadge(snapshot: snapshot, now: Date())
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

    init(snapshot: Snapshot?, now: Date) {
        if let s = snapshot?.rolled(to: now) {
            if let week = s.weekLimit {
                (caption, value) = ("Weekly", Fmt.percent(week.used(at: now)))
            } else {
                (caption, value) = ("Today", Fmt.moneyShort(s.today.cost))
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
