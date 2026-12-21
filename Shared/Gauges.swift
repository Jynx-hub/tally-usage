import SwiftUI
import WidgetKit

struct Ring: View {
    var progress: Double
    var lineWidth: CGFloat
    var color: Color
    var track: Color

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            if progress > 0 {
                Circle()
                    .trim(from: 0, to: min(progress, 1))
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
        }
        .padding(lineWidth / 2)
    }
}

/// A limit's used share as a bar, with a tick at how far through the window we are.
/// Fill past the tick means you're burning faster than the window allows.
struct LimitBar: View {
    var used: Double
    var elapsed: Double?
    var palette: Palette
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fill = min(max(used, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.track)
                if fill > 0 {
                    Capsule().fill(palette.accent)
                        .frame(width: max(height, w * fill))
                        .widgetAccentable()
                }
                if let e = elapsed, e > 0, e < 1 {
                    RoundedRectangle(cornerRadius: 0.75)
                        .fill(palette.ink.opacity(0.55))
                        .frame(width: 1.5, height: height + 4)
                        .offset(x: w * e - 0.75)
                }
            }
        }
        .frame(height: height)
    }
}

/// One bar per day, scaled to the busiest day shown.
struct DayBars: View {
    var days: [DayStat]
    var highlight: String?
    var palette: Palette
    var spacing: CGFloat = 3
    /// The day under the pointer, or nil once it leaves the chart.
    var onHover: ((String?) -> Void)? = nil
    var onTap: ((String) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let top = max(days.map(\.cost).max() ?? 0, 0.01)
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(days) { d in
                    let isAccent = d.cost > 0 && d.day == highlight
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(d.cost <= 0 ? palette.line : (isAccent ? palette.accent : palette.bar))
                        .frame(height: d.cost <= 0 ? 2 : max(3, geo.size.height * d.cost / top))
                        .widgetAccentable(isAccent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            // One tracker for the whole chart, mapped by x: per-bar onHover left the gaps dead
            // and could miss an exit on a fast sweep, leaving the wrong bar lit.
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): onHover?(day(at: point.x, width: geo.size.width))
                case .ended: onHover?(nil)
                }
            }
            .onTapGesture { point in
                if let d = day(at: point.x, width: geo.size.width) { onTap?(d) }
            }
        }
    }

    /// The day whose column holds x. Each gap is split between the bars on either side.
    func day(at x: CGFloat, width: CGFloat) -> String? {
        guard !days.isEmpty, width > 0 else { return nil }
        let pitch = (width + spacing) / CGFloat(days.count)
        let i = Int(((x + spacing / 2) / pitch).rounded(.down))
        return days[min(max(i, 0), days.count - 1)].day
    }
}

struct LimitRow: View {
    let window: LimitWindow
    let now: Date
    var compact = false
    /// Says which tool the limit belongs to.
    var named = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        let used = window.used(at: now)
        VStack(alignment: .leading, spacing: compact ? 4 : 5) {
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if named {
                        ToolLabel(tool: window.tool, text: window.label(named: true))
                    } else {
                        Text(window.label)
                    }
                }
                .font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
                Spacer(minLength: 8)
                Text(Fmt.percent(used)).font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
            }
            LimitBar(used: used / 100, elapsed: window.elapsed(at: now), palette: p, height: compact ? 5 : 6)
            HStack(alignment: .firstTextBaseline) {
                Text(paceText).font(TallyFont.ui(11)).foregroundStyle(isBehind ? p.accent : p.muted)
                Spacer(minLength: 8)
                Text(resetText).font(TallyFont.ui(11)).foregroundStyle(p.muted)
            }
            .lineLimit(1)
        }
    }

    private var isBehind: Bool {
        switch window.pace(at: now) {
        case .runsOut, .limitReached: return true
        default: return false
        }
    }

    private var paceText: String {
        let pace: String
        switch window.pace(at: now) {
        case .reset: pace = "New window"
        case .onPace: pace = "On pace"
        case .limitReached: pace = "Limit reached"
        case .runsOut(let d): pace = "Runs out " + (compact ? Fmt.weekdayHour(d, now: now) : Fmt.weekdayTime(d, now: now))
        }
        return window.isStale(at: now) ? "As of \(Fmt.weekdayTime(window.capturedAt, now: now)) · \(pace)" : pace
    }

    private var resetText: String {
        if now >= window.resetsAt { return "" }
        return "Resets " + (compact ? Fmt.weekdayHour(window.resetsAt, now: now) : Fmt.weekdayTime(window.resetsAt, now: now))
    }
}

struct DayRow: View {
    let day: DayStat
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Fmt.dayLabel(day.day, now: now)).font(TallyFont.ui(12)).foregroundStyle(p.ink)
            Spacer(minLength: 8)
            Text(Fmt.tokens(day.tokens)).font(TallyFont.ui(11)).foregroundStyle(p.muted)
            Text(Fmt.money(day.cost)).font(TallyFont.ui(12, .medium)).foregroundStyle(p.ink)
                .frame(minWidth: 58, alignment: .trailing)
        }
    }
}
