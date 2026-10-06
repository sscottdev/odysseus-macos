import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// The calendar screen (static/js/calendar.js): toolbar, calendar filter chips,
/// the day/week/month/year/agenda grids, the selected-day panel, and the
/// event editor and accounts sheets (Features/Calendar/Events).
struct CalendarView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var cal = CalendarGridModel()
    @State private var editor: EditorTarget?
    @State private var showAccounts = false
    @State private var showFilters = true
    @State private var notice: String?
    @AppStorage("cal-wk-hour-px") private var hourHeight = 64.0
    @FocusState private var focused: Bool

    struct EditorTarget: Identifiable {
        let id = UUID()
        let eventID: String?
        let day: Date
    }

    var body: some View {
        FeatureScreen(Feature.calendar.title, symbol: Feature.calendar.symbol) {
            VStack(alignment: .leading, spacing: 8) {
                toolbar
                if showFilters, cal.calendarList.count > 1 { filterChips }
                Loadable(state: cal.calendars, retry: { Task { await cal.load(model.client) } }) { _ in
                    grid
                }
                if [.day, .week, .month].contains(cal.mode), let day = cal.selectedDay {
                    DayDetail(cal: cal, day: day, open: openEvent, create: newEvent)
                }
            }
            .padding(16)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down, action: handleKey)
        .onAppear { focused = true }
        .task { await cal.load(model.client) }
        .task(id: "\(cal.range.start)|\(cal.range.end)") { await cal.loadEvents(model.client) }
        .task(id: cal.query) {
            try? await Task.sleep(for: .milliseconds(250))
            await cal.loadSearchPool(model.client)
        }
        .sheet(item: $editor, onDismiss: { Task { await cal.loadEvents(model.client) } }) { target in
            CalendarEventEditor(model: model, eventID: target.eventID, day: target.day)
                .frame(minWidth: 520, minHeight: 480)
        }
        .sheet(isPresented: $showAccounts, onDismiss: { Task { await cal.refresh(model.client) } }) {
            CalendarAccountsView(model: model)
                .frame(minWidth: 560, minHeight: 480)
        }
    }

    // MARK: Toolbar (web .cal-toolbar)

    private var toolbar: some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            CalButton(label: "Previous", action: { cal.step(-1) }) { Image(systemName: "arrow.left") }
            CalButton(label: "Today", action: cal.goToday) { Text("Today").font(.ody(10)).opacity(0.5) }
            Text(cal.title).font(.ody(13, .semibold)).lineLimit(1).padding(.horizontal, 6)
            CalButton(label: "Next", action: { cal.step(1) }) { Image(systemName: "arrow.right") }
            if let notice = notice ?? cal.eventsError {
                Text(notice).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                ForEach(CalendarGridModel.Mode.allCases) { m in
                    if m != CalendarGridModel.Mode.allCases.first {
                        Rectangle().fill(p.border).frame(width: 1)
                    }
                    Button { cal.show(m) } label: {
                        Text(m.title).font(.ody(11, cal.mode == m ? .semibold : .regular))
                            .opacity(cal.mode == m ? 1 : 0.6)
                            .padding(.horizontal, 9).frame(maxHeight: .infinity)
                            .background(cal.mode == m ? p.tint(12) : .clear)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("\(m.title) view (\(m.rawValue.prefix(1).uppercased()))")
                }
            }
            .frame(height: 24)
            .clipShape(.rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.border))
            CalButton(label: "Calendar accounts", action: { showAccounts = true }) { Image(systemName: "gearshape") }
            CalButton(label: "Refresh", action: { Task { await cal.refresh(model.client) } }) {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(cal.refreshing ? 360 : 0))
                    .animation(cal.refreshing ? .linear(duration: 0.7).repeatForever(autoreverses: false) : .default,
                               value: cal.refreshing)
            }
            Menu {
                ForEach(cal.calendarList) { c in
                    Button(c.name) { Task { await export(c) } }
                }
            } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .frame(width: 30, height: 24)
            .background(p.tint(6), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.border))
            .help("Export .ics")
            .accessibilityLabel("Export .ics")
            if cal.calendarList.count > 1 {
                CalButton(label: showFilters ? "Hide calendars" : "Show calendars", action: { showFilters.toggle() }) {
                    Text(showFilters ? "− calendars" : "+ calendars").font(.ody(11))
                }
            }
            NewButton { newEvent(cal.date(cal.selectedDay ?? cal.today)) }
        }
        .foregroundStyle(p.fg)
    }

    // MARK: Filter chips (web .cal-filters / .cal-filter-item)

    private var filterChips: some View {
        let p = theme.palette
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(cal.calendarList) { c in
                    let off = cal.hidden.contains(c.href)
                    HStack(spacing: 4) {
                        Circle().fill(Color(calendarHex: c.color) ?? p.accent).frame(width: 7, height: 7)
                        Text(c.name).font(.ody(10)).strikethrough(off)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(p.tint(5), in: .capsule)
                    .overlay(Capsule().stroke(p.border))
                    .opacity(off ? 0.25 : 1)
                    .contentShape(.capsule)
                    .onTapGesture {
                        let flags = NSEvent.modifierFlags
                        cal.toggle(c.href, individually: !flags.isDisjoint(with: [.shift, .command, .control]))
                    }
                    .help("Click to show only \(c.name); ⌘-click to toggle")
                    .accessibilityLabel("\(c.name) calendar, \(off ? "hidden" : "shown")")
                    .accessibilityAddTraits(.isButton)
                }
            }
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private var grid: some View {
        switch cal.mode {
        case .month: MonthGrid(cal: cal, open: openEvent)
        case .week: TimeGrid(cal: cal, days: cal.days(from: cal.range.start, count: 7), hourHeight: $hourHeight,
                             open: openEvent, create: newEvent)
        case .day: TimeGrid(cal: cal, days: [cal.anchor], hourHeight: $hourHeight, open: openEvent, create: newEvent)
        case .year: YearGrid(cal: cal)
        case .agenda: AgendaList(cal: cal, open: openEvent)
        }
    }

    // MARK: Actions

    private func openEvent(_ e: CalendarEvent) {
        editor = EditorTarget(eventID: e.uid, day: cal.date(e.allDay ? e.dtstart : e.startLocal(calendar: cal.cal).day))
    }

    private func newEvent(_ day: Date) { editor = EditorTarget(eventID: nil, day: day) }

    /// Web: window.open(/api/calendar/export/{id}); natively a save panel.
    private func export(_ c: CalendarInfo) async {
        do {
            let data = try await model.client.exportCalendar(id: c.href)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(c.name).ics"
            panel.allowedContentTypes = [UTType(filenameExtension: "ics") ?? .calendarEvent]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            notice = "Exported \(c.name)"
        } catch {
            notice = "Export failed: \(AppModel.describe(error))"
        }
    }

    /// Web: ← / → / T; natively also D W M Y A for views, + − 0 for hour zoom, N / ↩ for a new event.
    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .leftArrow: cal.step(-1)
        case .rightArrow: cal.step(1)
        case .return: newEvent(cal.date(cal.selectedDay ?? cal.today))
        case .escape:
            guard !cal.query.isEmpty else { return .ignored }
            cal.query = ""
        default:
            switch press.characters.lowercased() {
            case "t": cal.goToday()
            case "d": cal.show(.day)
            case "w": cal.show(.week)
            case "m": cal.show(.month)
            case "y": cal.show(.year)
            case "a": cal.show(.agenda)
            case "n": newEvent(cal.date(cal.selectedDay ?? cal.today))
            case "+", "=": hourHeight = min(TimeGrid.zoomRange.upperBound, hourHeight + 12)
            case "-", "_": hourHeight = max(TimeGrid.zoomRange.lowerBound, hourHeight - 12)
            case "0": hourHeight = 64
            default: return .ignored
            }
        }
        return .handled
    }
}

/// The web's .cal-nav button: 24px, fg-tinted fill, 1px border, radius 5.
private struct CalButton<Label: View>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    let action: () -> Void
    @ViewBuilder var content: Label
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            content
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8).frame(minWidth: 30, minHeight: 24)
                .background(p.tint(hover ? 12 : 6), in: .rect(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.border))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
