import SwiftUI
import WidgetKit

// Widget layouts live in Shared so the app can render them for previews.
// The widget extension wraps them in `containerBackground`.

struct SmallWidgetView: View {
    let snapshot: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        if let week = snapshot.weekLimit(at: now) {
            let used = week.used(at: now)
            VStack(alignment: .leading, spacing: 0) {
                if snapshot.tabs.isEmpty {
                    heading(week, p) { Text("Week") }
                } else {
                    // A long pace needs the name's room, and the logo still says which tool it is.
                    ViewThatFits(in: .horizontal) {
                        heading(week, p) { ToolLabel(tool: week.tool, text: week.tool.name, logoSize: 12) }
                        heading(week, p) {
                            // Centers the logo on the capitals beside it; on its own it would stand on the baseline.
                            ToolLogo(tool: week.tool).alignmentGuide(.firstTextBaseline) { $0.height * 0.78 }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(week.tool.name), \(shortPace(week))")
                }
                Spacer(minLength: 6)
                ZStack {
                    Ring(progress: used / 100, lineWidth: 8, color: p.accent, track: p.track)
                    VStack(spacing: 1) {
                        Text(Fmt.percent(used)).font(TallyFont.ui(22, .medium))
                            .foregroundStyle(p.ink)
                        if now < week.resetsAt {
                            Text(Fmt.weekdayHour(week.resetsAt, now: now)).font(TallyFont.ui(10))
                                .foregroundStyle(p.muted)
                        }
                    }
                }
                .frame(width: 86, height: 86)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 6)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Fmt.money(snapshot.today.cost)).font(TallyFont.ui(15, .medium))
                        .foregroundStyle(p.ink)
                    Text("today").font(TallyFont.ui(11)).foregroundStyle(p.muted)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(todayLabel(snapshot, now)).font(TallyFont.ui(11)).foregroundStyle(p.muted)
                Text(Fmt.money(snapshot.today.cost)).font(TallyFont.ui(26, .medium))
                    .foregroundStyle(p.ink).minimumScaleFactor(0.7).lineLimit(1)
                Text("\(Fmt.tokens(snapshot.today.tokens)) tokens").font(TallyFont.ui(11)).foregroundStyle(p.muted)
                Spacer(minLength: 8)
                DayBars(days: Array(snapshot.days.suffix(7)), highlight: snapshot.today.day, palette: p, spacing: 4)
                    .frame(height: 40)
            }
        }
    }

    private func heading(_ week: LimitWindow, _ p: Palette, @ViewBuilder _ label: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            label().font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
            Spacer(minLength: 4)
            Text(shortPace(week)).font(TallyFont.ui(11))
                .foregroundStyle(isBehind(week) ? p.accent : p.muted)
                .lineLimit(1)
        }
    }

    private func isBehind(_ w: LimitWindow) -> Bool {
        switch w.pace(at: now) {
        case .runsOut, .limitReached: return true
        default: return false
        }
    }

    private func shortPace(_ w: LimitWindow) -> String {
        switch w.pace(at: now) {
        case .reset: return "Reset"
        case .onPace: return "On pace"
        case .limitReached: return "Maxed"
        case .runsOut(let d): return "Out " + Fmt.weekdayHour(d, now: now)
        }
    }
}

struct MediumWidgetView: View {
    let snapshot: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(todayLabel(snapshot, now)).font(TallyFont.ui(11)).foregroundStyle(p.muted)
                Text(Fmt.money(snapshot.today.cost)).font(TallyFont.ui(28, .medium))
                    .foregroundStyle(p.ink).minimumScaleFactor(0.7).lineLimit(1)
                Text("\(Fmt.tokens(snapshot.today.tokens)) tokens").font(TallyFont.ui(11)).foregroundStyle(p.muted)
                Spacer(minLength: 8)
                HStack(spacing: 16) {
                    stat("Month", snapshot.monthToDate, p)
                    stat("30 days", snapshot.last30, p)
                }
            }
            .frame(width: 132, alignment: .leading)

            VStack(alignment: .leading, spacing: 10) {
                DayBars(days: Array(snapshot.days.suffix(14)), highlight: snapshot.today.day, palette: p)
                    .frame(maxHeight: .infinity)
                let weeks = snapshot.listedLimits.filter { $0.kind == "seven_day" }
                if !weeks.isEmpty {
                    // A grid, so the bars of several tools start and end together.
                    Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                        ForEach(weeks) { week in
                            let used = week.used(at: now)
                            GridRow {
                                Group {
                                    if snapshot.tabs.isEmpty {
                                        Text("Week")
                                    } else {
                                        ToolLabel(tool: week.tool, text: week.tool.name, logoSize: 12)
                                    }
                                }
                                .gridColumnAlignment(.leading)
                                LimitBar(used: used / 100, elapsed: week.elapsed(at: now), palette: p, height: 5)
                                Text(Fmt.percent(used)).gridColumnAlignment(.trailing)
                            }
                        }
                    }
                    .font(TallyFont.ui(11, .medium)).foregroundStyle(p.ink)
                }
            }
        }
    }

    private func stat(_ label: String, _ value: Double, _ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(TallyFont.ui(10)).foregroundStyle(p.muted)
            Text(Fmt.money(value)).font(TallyFont.ui(13, .medium)).foregroundStyle(p.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct LargeWidgetView: View {
    let snapshot: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        let recent = snapshot.days.reversed().filter { $0.requests > 0 && $0.day != snapshot.today.day }.prefix(4)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(todayLabel(snapshot, now)).font(TallyFont.ui(11)).foregroundStyle(p.muted)
                    Text(Fmt.money(snapshot.today.cost)).font(TallyFont.ui(30, .medium))
                        .foregroundStyle(p.ink)
                    Text("\(Fmt.tokens(snapshot.today.tokens)) tokens · \(Fmt.requests(snapshot.today.requests))")
                        .font(TallyFont.ui(11)).foregroundStyle(p.muted)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 6) {
                    trailingStat("Month", snapshot.monthToDate, p)
                    trailingStat("30 days", snapshot.last30, p)
                }
            }

            if !snapshot.limits.isEmpty {
                VStack(spacing: 10) {
                    ForEach(snapshot.listedLimits) { LimitRow(window: $0, now: now, compact: true, named: !snapshot.tabs.isEmpty) }
                }
                .padding(.top, 16)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Last 30 days").font(TallyFont.ui(11, .medium)).foregroundStyle(p.ink)
                    Spacer()
                    Text("avg \(Fmt.money(snapshot.avgPerActiveDay))/day").font(TallyFont.ui(11))
                        .foregroundStyle(p.muted)
                }
                DayBars(days: snapshot.days, highlight: snapshot.today.day, palette: p, spacing: 2)
                    .frame(maxHeight: .infinity)
            }
            .padding(.top, 16)

            if !recent.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(recent)) { DayRow(day: $0, now: now) }
                }
                .padding(.top, 12)
            }
        }
    }

    private func trailingStat(_ label: String, _ value: Double, _ p: Palette) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(label).font(TallyFont.ui(10)).foregroundStyle(p.muted)
            Text(Fmt.money(value)).font(TallyFont.ui(14, .medium)).foregroundStyle(p.ink)
        }
    }
}

struct EmptyWidgetView: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Palette.of(scheme)
        VStack(alignment: .leading, spacing: 4) {
            Text("Tally").font(TallyFont.ui(13, .medium)).foregroundStyle(p.ink)
            Text("Open Tally to start counting.").font(TallyFont.ui(11)).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// "Today · API est.", or "Today · as of 9:12 PM" when the app hasn't refreshed in a while.
func todayLabel(_ s: Snapshot, _ now: Date) -> String {
    s.isStale(at: now) ? "Today · as of \(Fmt.time(s.generatedAt))" : "Today · API est."
}
