import OdysseusKit
import SwiftUI

/// The panel under month/week/day (web _dayDetailHTML, .cal-day-detail):
/// search across events, the selected day's header and its events.
struct DayDetail: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var cal: CalendarGridModel
    let day: String
    let open: (CalendarEvent) -> Void
    let create: (Date) -> Void
    var delete: ((CalendarEvent) -> Void)?

    var body: some View {
        let p = theme.palette
        let searching = !cal.query.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(p.muted)
                TextField("Search all events…", text: $cal.query).textFieldStyle(.plain).font(.ody(11))
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(Color.mix(p.fg, p.bg, 0.05), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.border))
            HStack {
                Text(cal.date(day).formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.ody(12, .semibold))
                if day == cal.today { Text("(Today)").font(.ody(12, .semibold)).foregroundStyle(p.accent) }
                Spacer()
                NewButton { create(cal.date(day)) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if searching {
                        let results = cal.searchResults
                        Text("\(results.count) result\(results.count == 1 ? "" : "s")").font(.ody(10)).foregroundStyle(p.muted)
                        if results.isEmpty { empty("No events match") }
                        ForEach(results) { e in
                            EventItem(cal: cal, event: e, showDate: true, open: open, delete: delete).onTapGesture { open(e) }
                        }
                    } else {
                        let events = cal.events(on: day)
                        if events.isEmpty { empty("No events") }
                        ForEach(events) { e in EventItem(cal: cal, event: e, open: open, delete: delete).onTapGesture { open(e) } }
                    }
                }
            }
        }
        .padding(.top, 8)
        .frame(height: 220)
        .overlay(alignment: .top) { Rectangle().fill(p.border).frame(height: 1) }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.ody(11)).opacity(0.3).padding(.vertical, 4)
    }
}

/// Upcoming three months grouped by day (web _renderAgenda, .cal-agenda).
struct AgendaList: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let open: (CalendarEvent) -> Void
    var delete: ((CalendarEvent) -> Void)?

    var body: some View {
        let p = theme.palette
        let groups = grouped
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if groups.isEmpty { EmptyState(symbol: "calendar", title: "No upcoming events").frame(height: 200) }
                ForEach(groups, id: \.day) { g in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(cal.date(g.day).formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            if g.day == cal.today {
                                Text("Today").font(.ody(10, .bold)).foregroundStyle(p.bg)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(p.accent, in: .capsule)
                            }
                        }
                        .font(.ody(12, .semibold))
                        if g.events.isEmpty { Text("No events").font(.ody(11)).opacity(0.3) }
                        ForEach(g.events) { e in EventItem(cal: cal, event: e, open: open, delete: delete).onTapGesture { open(e) } }
                    }
                }
            }
        }
    }

    private var grouped: [(day: String, events: [CalendarEvent])] {
        let (start, end) = cal.range
        var byDay = Dictionary(grouping: cal.visibleEvents) { $0.startLocal(calendar: cal.cal).day }
        if cal.today >= start, cal.today < end, byDay[cal.today] == nil { byDay[cal.today] = [] }
        return byDay.keys.sorted().map { ($0, byDay[$0] ?? []) }
    }
}

/// An event card (web .cal-event-item): colour dot, bold name, time, location.
struct EventItem: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let event: CalendarEvent
    var showDate = false
    var open: ((CalendarEvent) -> Void)?
    var delete: ((CalendarEvent) -> Void)?
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        HStack(alignment: .top, spacing: 9) {
            Circle().fill(cal.color(event, fallback: p.accent)).frame(width: 9, height: 9).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary).font(.ody(13, .bold)).fixedSize(horizontal: false, vertical: true)
                Text(when).font(.ody(11, .medium)).opacity(0.68)
                if let loc = event.location, !loc.isEmpty { Text(loc).font(.ody(11)).opacity(0.58) }
            }
            Spacer(minLength: 0)
            if let open, let delete {
                Menu { EventMenu(event: event, open: open, delete: delete) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(p.muted)
                        .frame(width: 22, height: 18).contentShape(.rect)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .opacity(hover ? 1 : 0.5)
                .help("More")
                .accessibilityLabel("More actions for \(event.summary)")
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(p.tint(hover ? 8 : 3.5), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.tint(hover ? 12 : 6)))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var when: String {
        let time: String
        if event.allDay {
            time = "All day"
        } else {
            let end = event.endLocal(calendar: cal.cal).minute.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) } ?? ""
            time = event.timeLabel(calendar: cal.cal) + " – " + end
        }
        guard showDate else { return time }
        let day = event.allDay ? event.dtstart : event.startLocal(calendar: cal.cal).day
        return cal.date(day).formatted(.dateTime.weekday(.wide).month(.wide).day()) + " · " + time
    }
}

/// The web's "+ New" pill (.cal-add-btn-text).
struct NewButton: View {
    @Environment(ThemeStore.self) private var theme
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(p.accent)
                    .rotationEffect(.degrees(hover ? 90 : 0))
                Text("New").font(.ody(11, .semibold))
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 9).frame(height: 24)
            .background(p.tint(hover ? 14 : 8), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.border))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.fast, value: hover)
        .help("New event")
    }
}
