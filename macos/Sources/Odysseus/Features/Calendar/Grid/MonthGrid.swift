import OdysseusKit
import SwiftUI

/// Month view (web _renderMonth, .cal-grid / .cal-week-row / .cal-day /
/// .cal-multiday): six week rows, up to three event rows per day, multi-day
/// events as bars across the row.
struct MonthGrid: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let open: (CalendarEvent) -> Void
    /// Drop of an event (uid) on a day (web month drag-and-drop).
    var move: (String, String) -> Void = { _, _ in }
    var delete: (CalendarEvent) -> Void = { _ in }

    private let headerHeight: CGFloat = 22

    var body: some View {
        let p = theme.palette
        let start = cal.range.start
        let month = cal.anchor.prefix(7)
        let visible = cal.visibleEvents
        let multi = Set(visible.filter { $0.isMultiDay(calendar: cal.cal) }.map(\.uid))
        GeometryReader { geo in
            let rowHeight = max(78, (geo.size.height - headerHeight - 6) / 6)
            ScrollView {
                VStack(spacing: 1) {
                    HStack(spacing: 1) {
                        ForEach(Array(cal.weekdaySymbols().enumerated()), id: \.offset) { _, wd in
                            Text(wd).font(.ody(10, .semibold)).opacity(0.4)
                                .frame(maxWidth: .infinity, minHeight: headerHeight)
                                .background(Color.mix(p.fg, p.bg, 0.05))
                        }
                    }
                    ForEach(0..<6, id: \.self) { row in
                        let rowStart = cal.add(row * 7, start)
                        let bars = cal.bars(rowStart: rowStart, in: visible)
                        HStack(spacing: 1) {
                            ForEach(cal.days(from: rowStart, count: 7), id: \.self) { day in
                                DayCell(cal: cal, day: day, inMonth: day.hasPrefix(month), barCount: bars.count,
                                        singles: cal.events(on: day).filter { !multi.contains($0.uid) },
                                        open: open, move: move, delete: delete)
                                    .frame(minHeight: rowHeight)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay(alignment: .topLeading) {
                            GeometryReader { row in
                                let w = row.size.width / 7
                                ForEach(bars) { bar in
                                    MultiDayBar(event: bar.event, color: cal.color(bar.event, fallback: p.accent))
                                        .frame(width: max(8, (Double(bar.span) - bar.startFrac - (1 - bar.endFrac)) * w - 2))
                                        .offset(x: (Double(bar.col) + bar.startFrac) * w + 1, y: 2 + Double(bar.slot) * 12)
                                        .onTapGesture { open(bar.event) }
                                        .draggable(bar.event.uid)
                                        .contextMenu { EventMenu(event: bar.event, open: open, delete: delete) }
                                }
                            }
                        }
                    }
                }
                .background(p.tint(8))
                .clipShape(.rect(cornerRadius: 6))
            }
            .scrollIndicators(.automatic)
        }
    }
}

private struct DayCell: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let day: String
    let inMonth: Bool
    let barCount: Int
    let singles: [CalendarEvent]
    let open: (CalendarEvent) -> Void
    let move: (String, String) -> Void
    let delete: (CalendarEvent) -> Void
    @State private var hover = false
    @State private var dropTarget = false

    var body: some View {
        let p = theme.palette
        let isToday = day == cal.today
        let isSelected = day == cal.selectedDay && !isToday
        VStack(alignment: .leading, spacing: 2) {
            Text(String(Int(day.suffix(2)) ?? 0))
                .font(.ody(10, isToday ? .heavy : isSelected ? .bold : .semibold))
                .foregroundStyle(isToday ? p.bg : isSelected ? p.accent : p.fg)
                .opacity(isToday || isSelected ? 1 : 0.7)
                .padding(.horizontal, isToday ? 6 : 0).padding(.vertical, isToday ? 1 : 0)
                .background(isToday ? p.accent : .clear, in: .capsule)
            ForEach(singles.prefix(3)) { e in
                EventRow(event: e, color: cal.color(e, fallback: p.accent), time: e.timeLabel(calendar: cal.cal))
                    .onTapGesture { open(e) }
                    .draggable(e.uid)
                    .contextMenu { EventMenu(event: e, open: open, delete: delete) }
            }
            if singles.count > 3 {
                Text("+\(singles.count - 3) more").font(.ody(9)).opacity(0.55).padding(.leading, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 3).padding(.bottom, 3).padding(.top, 4 + CGFloat(barCount) * 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background(p, isToday: isToday, isSelected: isSelected))
        .overlay {
            if isToday || isSelected {
                RoundedRectangle(cornerRadius: 8).strokeBorder(isToday ? p.accent : p.accent.opacity(0.65), lineWidth: 2)
            }
        }
        .overlay {
            if dropTarget { RoundedRectangle(cornerRadius: 8).strokeBorder(p.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 3])) }
        }
        .opacity(inMonth ? 1 : 0.25)
        .contentShape(.rect)
        .dropDestination(for: String.self) { uids, _ in
            guard let uid = uids.first else { return false }
            move(uid, day)
            return true
        } isTargeted: { dropTarget = $0 }
        .onHover { hover = $0 }
        .onTapGesture { cal.select(day) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cal.date(day).formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func background(_ p: Palette, isToday: Bool, isSelected: Bool) -> some View {
        Group {
            if isToday { RoundedRectangle(cornerRadius: 8).fill(Color.mix(p.accent, p.bg, 0.15)) }
            else if isSelected { RoundedRectangle(cornerRadius: 8).fill(Color.mix(p.accent, p.bg, 0.12)) }
            else { Rectangle().fill(hover ? Color.mix(p.fg, p.bg, 0.05) : p.bg) }
        }
        .background(p.bg)
    }
}

/// One event in a month cell (web .cal-event-row): colour dot, time, name.
struct EventRow: View {
    @Environment(ThemeStore.self) private var theme
    let event: CalendarEvent
    let color: Color
    let time: String
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            if !time.isEmpty {
                Text(time).font(.ody(10, .semibold)).monospacedDigit().opacity(0.72)
            }
            Text(importanceMark + event.summary).font(.ody(10, .semibold)).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hover ? p.tint(10) : .clear, in: .rect(cornerRadius: 4))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .help(event.summary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var importanceMark: String {
        switch event.importance {
        case "critical": "!! "
        case "high": "! "
        default: ""
        }
    }
}

/// A multi-day event bar (web .cal-multiday): 12px, 9pt bold, readable ink.
private struct MultiDayBar: View {
    let event: CalendarEvent
    let color: Color

    var body: some View {
        Text(event.summary)
            .font(.ody(9, .bold)).lineLimit(1)
            .foregroundStyle(color.readableInk)
            .padding(.horizontal, 5)
            .frame(height: 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color, in: .rect(cornerRadius: 4))
            .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
            .help(event.summary)
            .accessibilityLabel(event.summary)
            .accessibilityAddTraits(.isButton)
    }
}

/// The per-event ⋯ menu (web `_showEventMoreMenu`): Edit, Delete.
struct EventMenu: View {
    let event: CalendarEvent
    let open: (CalendarEvent) -> Void
    let delete: (CalendarEvent) -> Void

    var body: some View {
        Button("Edit", systemImage: "pencil") { open(event) }
        Button("Delete", systemImage: "trash", role: .destructive) { delete(event) }
    }
}
