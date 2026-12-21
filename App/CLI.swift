import AppKit
import SwiftUI

/// Command-line modes for checking the app without opening it:
///   Tally --scan-once [--dump-days N] [--write-snapshot]
///   Tally --render-previews <dir> [--sample [claude,codex,…]]
///   Tally --statusline [-- command…]   (see Statusline)
enum CLI {
    @MainActor
    static func handle(_ args: [String]) -> Bool {
        if args.contains("--scan-once") {
            let started = Date()
            let stats = Core.shared.scan()
            let seconds = Date().timeIntervalSince(started)
            let mb = Double(stats.bytesRead) / 1_048_576
            let line = String(format: "scanned %d files (%d read, %.0f MB), %d usage lines in %.2fs; %d unique requests stored\n",
                              stats.filesSeen, stats.filesRead, mb, stats.rows, seconds, Core.shared.store.rowCount())
            FileHandle.standardError.write(Data(line.utf8))
            if let n = value(after: "--dump-days", in: args).flatMap(Int.init) {
                print(Core.shared.dumpDays(n))
            }
            if args.contains("--write-snapshot") {
                try? SnapshotStore.save(Core.shared.buildSnapshot())
            }
            return true
        }
        if let dir = value(after: "--render-previews", in: args) {
            var snapshot: Snapshot?
            if args.contains("--sample") {
                let tools = value(after: "--sample", in: args)?.split(separator: ",").compactMap { Tool(rawValue: String($0)) } ?? []
                snapshot = tools.isEmpty ? .sample : .sample(tools)
            }
            PreviewRenderer.render(to: URL(fileURLWithPath: dir), snapshot: snapshot ?? Core.shared.buildSnapshot())
            return true
        }
        return false
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}

/// Draws each widget size and the popover to 2x PNGs, light and dark, from your data or the sample.
@MainActor
enum PreviewRenderer {
    static func render(to dir: URL, snapshot snap: Snapshot) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let engine = Engine(preview: snap)
        let busiest = snap.days.max { $0.cost < $1.cost }?.day
        for scheme in [ColorScheme.light, .dark] {
            let tag = scheme == .dark ? "dark" : "light"
            write(WidgetFrame(size: CGSize(width: 170, height: 170)) { SmallWidgetView(snapshot: snap, now: now) },
                  scheme, dir.appendingPathComponent("widget-small-\(tag).png"))
            write(WidgetFrame(size: CGSize(width: 364, height: 170)) { MediumWidgetView(snapshot: snap, now: now) },
                  scheme, dir.appendingPathComponent("widget-medium-\(tag).png"))
            write(WidgetFrame(size: CGSize(width: 364, height: 382)) { LargeWidgetView(snapshot: snap, now: now) },
                  scheme, dir.appendingPathComponent("widget-large-\(tag).png"))
            write(DashboardView().environmentObject(engine),
                  scheme, dir.appendingPathComponent("popover-\(tag).png"))
            write(DashboardView(expanded: busiest).environmentObject(engine),
                  scheme, dir.appendingPathComponent("popover-expanded-\(tag).png"))
            for tab in snap.tabs {
                write(DashboardView().environmentObject(Engine(preview: snap, tab: tab.tool)),
                      scheme, dir.appendingPathComponent("popover-\(tab.tool.rawValue)-\(tag).png"))
            }
            write(MenuBarStrip(snapshot: snap, now: now),
                  scheme, dir.appendingPathComponent("menubar-\(tag).png"))
        }
        if let badge = MenuBarBadge(snapshot: snap, now: now).image() {
            print("menu bar badge: \(badge.size.width)×\(badge.size.height) pt")
        }
        print("wrote previews to \(dir.path)")
    }

    private static func write<V: View>(_ view: V, _ scheme: ColorScheme, _ url: URL) {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme))
        host.appearance = appearance
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// A slice of menu bar with the badge tinted the way the system tints template images, for previews only.
struct MenuBarStrip: View {
    let snapshot: Snapshot?
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "wifi")
            if let image = MenuBarBadge(snapshot: snapshot, now: now).image() {
                Image(nsImage: image).renderingMode(.template)
            }
            Text(now.formatted(.dateTime.weekday().month().day().hour().minute()).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " at", with: " ")).font(.system(size: 13)).fixedSize()
        }
        .foregroundStyle(scheme == .dark ? Color.white : Color.black)
        .padding(.horizontal, 12)
        .frame(height: 33)
        .background(scheme == .dark ? Color(hex: 0x24262B) : Color(hex: 0xE9E7E4))
    }
}

/// A desktop-ish backdrop with the widget's rounded card, for previews only.
struct WidgetFrame<Content: View>: View {
    let size: CGSize
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content()
            .padding(16)
            .frame(width: size.width, height: size.height)
            .background(Palette.of(scheme).paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(24)
            .background(scheme == .dark ? Color(hex: 0x2B3038) : Color(hex: 0x9BA4AF))
    }
}
