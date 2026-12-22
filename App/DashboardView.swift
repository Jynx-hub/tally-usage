import SwiftUI

/// The menu bar popover: today's spend, limits and 30 days of bars. Tapping a bar opens that day.
struct DashboardView: View {
    @EnvironmentObject private var engine: Engine
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: String?
    @State private var expanded: String?

    init(expanded: String? = nil) {
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        let p = Palette.of(scheme)
        let now = Date()
        VStack(alignment: .leading, spacing: 0) {
            if let s = engine.snapshot?.rolled(to: now), s.historyStart == nil, engine.progress == nil {
                noHistory(p)
            } else if let all = engine.snapshot?.rolled(to: now) {
                let s = all.view(engine.tab)
                if !all.tabs.isEmpty {
                    ToolSwitcher(tools: all.tabs.map(\.tool), selection: $engine.tab)
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                }
                header(s, p)
                    .padding(.horizontal, 16)
                    .padding(.top, all.tabs.isEmpty ? 16 : 12)
                    .padding(.bottom, 16)
                if !s.limits.isEmpty {
                    VStack(spacing: 14) {
                        ForEach(s.listedLimits) { LimitRow(window: $0, now: now, named: !s.tabs.isEmpty) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                Rectangle().fill(p.line).frame(height: 1)
                chart(s, p, now)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                if let day = expanded.flatMap({ e in s.days.first { $0.day == e && $0.requests > 0 } }) {
                    DayDetail(day: day, now: now)
                        .contentShape(Rectangle())
                        .onTapGesture { toggle(day.day) }
                        .padding(.horizontal, 8)
                        .padding(.top, -6)
                        .padding(.bottom, 8)
                }
            } else {
                firstRun(p)
            }
            Rectangle().fill(p.line).frame(height: 1)
            footer(p)
        }
        .frame(width: 380)
        .background(p.paper)
    }

    // MARK: Sections

    private func header(_ s: Snapshot, _ p: Palette) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today · API est.").font(TallyFont.ui(11)).foregroundStyle(p.muted)
                Text(Fmt.money(s.today.cost)).font(TallyFont.ui(30, .medium))
                    .foregroundStyle(p.ink)
                Text("\(Fmt.tokens(s.today.tokens)) tokens · \(Fmt.requests(s.today.requests))")
                    .font(TallyFont.ui(11)).foregroundStyle(p.muted)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 8) {
                stat("This month", s.monthToDate, p)
                stat("30 days", s.last30, p)
            }
        }
    }

    private func stat(_ label: String, _ value: Double, _ p: Palette) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(label).font(TallyFont.ui(11)).foregroundStyle(p.muted)
            Text(Fmt.money(value)).font(TallyFont.ui(15, .medium)).foregroundStyle(p.ink)
        }
    }

    private func chart(_ s: Snapshot, _ p: Palette, _ now: Date) -> some View {
        let focus = hovered.flatMap { h in s.days.first { $0.day == h } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if let f = focus {
                    Text(Fmt.dayLabel(f.day, now: now)).font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
                    Spacer()
                    Text("\(Fmt.tokens(f.tokens)) tokens · \(Fmt.money(f.cost))")
                        .font(TallyFont.ui(11)).foregroundStyle(p.muted)
                } else {
                    Text("Last 30 days").font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
                    Spacer()
                    Text("avg \(Fmt.money(s.avgPerActiveDay))/day")
                        .font(TallyFont.ui(11)).foregroundStyle(p.muted)
                }
            }
            DayBars(days: s.days, highlight: hovered ?? expanded ?? s.today.day, palette: p, spacing: 3,
                    onHover: { day in
                        if hovered != day { hovered = day }
                    },
                    onTap: { day in
                        if s.days.contains(where: { $0.day == day && $0.requests > 0 }) { toggle(day) }
                    })
                .frame(height: 64)
        }
    }

    private func firstRun(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reading your history").font(TallyFont.ui(13, .medium)).foregroundStyle(p.ink)
            Text("The first pass reads every session once and takes about a minute.")
                .font(TallyFont.ui(11)).foregroundStyle(p.muted)
            LimitBar(used: engine.progress ?? 0, elapsed: nil, palette: p)
        }
        .padding(16)
    }

    private func noHistory(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No usage yet").font(TallyFont.ui(13, .medium)).foregroundStyle(p.ink)
            Text("Tally reads the logs that Claude Code, Codex, Gemini CLI, OpenCode and Copilot CLI keep on this Mac. Use any of them and it shows up here within a minute.")
                .font(TallyFont.ui(11)).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func footer(_ p: Palette) -> some View {
        HStack(spacing: 10) {
            Text(statusText).font(TallyFont.ui(11)).foregroundStyle(p.muted).lineLimit(1)
            if engine.overridesBroken {
                Text("Price overrides ignored")
                    .font(TallyFont.ui(11)).foregroundStyle(p.accent)
                    .help("price-overrides.json isn't valid JSON, so Tally is using its built-in prices.")
            } else if let s = engine.snapshot?.view(engine.tab), !s.unpricedModels.isEmpty {
                Text("\(s.unpricedModels.count) unpriced")
                    .font(TallyFont.ui(11)).foregroundStyle(p.accent)
                    .help("No price for \(s.unpricedModels.joined(separator: ", ")). It counts as $0 until you add one under Change prices.")
            }
            Spacer()
            Button { engine.refresh() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(p.muted)
            .help("Refresh now")
            Menu {
                Toggle("Open at login", isOn: Binding(get: { engine.opensAtLogin },
                                                       set: { engine.setOpensAtLogin($0) }))
                Button("Change prices…") { engine.openPriceOverrides() }
                if needsLimitSetup {
                    Button("Show Claude limits…") { engine.openLimitSetup() }
                }
                Divider()
                Button("Quit Tally") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(p.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    /// Only Claude Code needs help sharing its limits. Codex writes them to its logs.
    private var needsLimitSetup: Bool {
        guard let s = engine.snapshot else { return false }
        return s.tools.contains(.claude) && !s.limits.contains { $0.tool == .claude }
    }

    private var statusText: String {
        if let progress = engine.progress { return "Indexing \(Int(progress * 100))%" }
        if let t = engine.lastScan { return "Updated \(Fmt.time(t))" }
        return "Starting…"
    }

    private func toggle(_ day: String) {
        withAnimation(.easeOut(duration: 0.15)) { expanded = expanded == day ? nil : day }
    }
}

/// All, then one tab per tool in use. Shown only when there's more than one.
/// When the names don't all fit, only the open tab keeps its name beside the logo.
private struct ToolSwitcher: View {
    let tools: [Tool]
    @Binding var selection: Tool?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(allNamed: true)
            row(allNamed: false)
        }
    }

    private func row(allNamed: Bool) -> some View {
        HStack(spacing: 2) {
            tab(nil, named: true)
            ForEach(tools) { tab($0, named: allNamed || $0 == selection) }
        }
    }

    private func tab(_ tool: Tool?, named: Bool) -> some View {
        let p = Palette.of(scheme)
        // A remembered tool that's no longer in use falls back to All.
        let isOn = tool == selection || tool == nil && !tools.contains { $0 == selection }
        let name = tool?.name ?? "All"
        return Button { selection = tool } label: {
            HStack(spacing: 5) {
                if let tool { ToolLogo(tool: tool) }
                if named {
                    Text(name).font(TallyFont.ui(12, .medium)).foregroundStyle(isOn ? p.ink : p.muted)
                        .fixedSize()
                }
            }
                .frame(height: 15)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isOn ? p.line.opacity(0.7) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(named ? "" : name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One day's spend split by model, shown under the chart while its bar is selected.
private struct DayDetail: View {
    let day: DayStat
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(p.muted)
                Text(Fmt.dayLabel(day.day, now: now)).font(TallyFont.ui(12)).foregroundStyle(p.ink)
                Spacer(minLength: 8)
                Text("\(Fmt.tokens(day.tokens)) tok").font(TallyFont.ui(11)).foregroundStyle(p.muted)
                Text(Fmt.money(day.cost)).font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
                    .frame(minWidth: 62, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(day.models.prefix(4)) { m in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Fmt.modelName(m.model)).font(TallyFont.ui(11)).foregroundStyle(p.ink)
                        Spacer(minLength: 8)
                        Text("\(Fmt.tokens(m.tokens)) tok").font(TallyFont.ui(11))
                            .foregroundStyle(p.muted)
                        Text(Fmt.money(m.cost)).font(TallyFont.ui(11)).foregroundStyle(p.ink)
                            .frame(minWidth: 62, alignment: .trailing)
                    }
                }
                if day.models.count > 4 {
                    Text("+\(day.models.count - 4) more").font(TallyFont.ui(11)).foregroundStyle(p.muted)
                }
                Text("In \(Fmt.tokens(day.input)) · Out \(Fmt.tokens(day.output)) · Cache write \(Fmt.tokens(day.cacheWrite)) · read \(Fmt.tokens(day.cacheRead))")
                    .font(TallyFont.ui(10.5)).foregroundStyle(p.muted)
                    .padding(.top, 2)
            }
            .padding(.leading, 18)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(p.line.opacity(0.55)))
    }
}
