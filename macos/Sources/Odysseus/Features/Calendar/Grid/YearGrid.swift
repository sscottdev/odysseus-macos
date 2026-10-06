import OdysseusKit
import SwiftUI

/// Year view (web _renderYear, .cal-year-*): twelve mini months; days with
/// events are tinted. A month opens month view; a day opens it selected.
struct YearGrid: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel

    var body: some View {
        let busy = busyDays
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4), spacing: 10) {
                ForEach(1...12, id: \.self) { m in
                    MiniMonth(cal: cal, first: String(format: "%04d-%02d-01", cal.year, m), busy: busy)
                }
            }
        }
    }

    /// Days with at least one visible event, counted once (web .cal-year-has).
    private var busyDays: [String: Int] {
        var out: [String: Int] = [:]
        let y = String(cal.year)
        for e in cal.visibleEvents {
            var d = e.startLocal(calendar: cal.cal).day
            let last = e.lastDay(calendar: cal.cal)
            if d < y + "-01-01" { d = y + "-01-01" }
            var guardrail = 0
            while d <= last, d.hasPrefix(y), guardrail < 366 {
                out[d, default: 0] += 1
                d = cal.add(1, d)
                guardrail += 1
            }
        }
        return out
    }
}

private struct MiniMonth: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let first: String
    let busy: [String: Int]
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let lead = cal.cal.dateComponents([.day], from: cal.date(cal.weekStart(first)), to: cal.date(first)).day ?? 0
        let count = cal.cal.range(of: .day, in: .month, for: cal.date(first))?.count ?? 30
        VStack(spacing: 4) {
            Text(cal.date(first).formatted(.dateTime.month(.abbreviated)))
                .font(.ody(11, .semibold))
                .foregroundStyle(hover ? p.accent : p.fg).opacity(hover ? 1 : 0.7)
            HStack(spacing: 1) {
                ForEach(Array(cal.weekdaySymbols(short: true).enumerated()), id: \.offset) { _, wd in
                    Text(wd).font(.ody(8)).opacity(0.3).frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 1) {
                // One ForEach so leading blanks (d < 1) and days never share an id.
                ForEach((1 - lead)...count, id: \.self) { d in
                    if d < 1 {
                        Color.clear.frame(height: 16)
                    } else {
                        let day = String(first.prefix(8)) + String(format: "%02d", d)
                        YearDay(cal: cal, day: day, number: d, events: busy[day] ?? 0)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(Color.mix(p.fg, p.bg, hover ? 0.08 : 0.03), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(hover ? p.accent : p.border))
        .offset(y: hover ? -1 : 0)
        .animation(Motion.fast, value: hover)
        .contentShape(.rect)
        .onHover { hover = $0 }
        .onTapGesture {
            cal.anchor = first
            cal.selectedDay = first
            cal.mode = .month
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(cal.date(first).formatted(.dateTime.month(.wide).year()))
    }
}

private struct YearDay: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let day: String
    let number: Int
    let events: Int
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let isToday = day == cal.today
        Text("\(number)")
            .font(.ody(9, isToday || hover ? .bold : .regular))
            .foregroundStyle(hover ? p.bg : isToday ? p.accent : p.fg)
            .opacity(hover || isToday || events > 0 ? 1 : 0.5)
            .frame(maxWidth: .infinity, minHeight: 16)
            .background(hover ? p.accent : events > 0 ? p.accent.opacity(isToday ? 0.25 : 0.15) : .clear,
                        in: .rect(cornerRadius: 2))
            .scaleEffect(hover ? 1.15 : 1)
            .zIndex(hover ? 1 : 0)
            .contentShape(.rect)
            .onHover { hover = $0 }
            .onTapGesture {
                cal.anchor = day
                cal.selectedDay = day
                cal.mode = .month
            }
            .help(events > 0 ? "\(events) event\(events == 1 ? "" : "s")" : "")
            .accessibilityLabel(cal.date(day).formatted(date: .complete, time: .omitted))
            .accessibilityAddTraits(.isButton)
    }
}
