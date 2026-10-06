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
    @Environment(\.undoManager) private var undoManager
    @State private var quickAdd = ""
    @State private var parsing = false
    @State private var confirmDelete: CalendarEvent?
    @State private var focus = CalendarFocus.shared

    struct EditorTarget: Identifiable {
        let id = UUID()
        let eventID: String?
        let day: Date
        var prefill: EventForm?
    }

    var body: some View {
        FeatureScreen(Feature.calendar.title, symbol: Feature.calendar.symbol) {
            VStack(alignment: .leading, spacing: 8) {
                toolbar
                quickAddRow
                if showFilters, cal.calendarList.count > 1 { filterChips }
                Loadable(state: cal.calendars, retry: { Task { await cal.load(model.client) } }) { _ in
                    grid
                }
                if [.day, .week, .month].contains(cal.mode), let day = cal.selectedDay {
                    DayDetail(cal: cal, day: day, open: openEvent, create: newEvent, delete: { confirmDelete = $0 })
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
        .task(id: focus.target) { await focusTarget() }
        .confirmationDialog("Delete \"\(confirmDelete?.summary ?? "")\"?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            if let e = confirmDelete {
                if Self.isRecurring(e) {
                    Button("Delete This Occurrence", role: .destructive) { delete(e, occurrenceOnly: true) }
                    Button("Delete All in Series", role: .destructive) { delete(e, occurrenceOnly: false) }
                } else {
                    Button("Delete", role: .destructive) { delete(e, occurrenceOnly: false) }
                }
            }
        }
        .sheet(item: $editor, onDismiss: { Task { await cal.loadEvents(model.client) } }) { target in
            CalendarEventEditor(model: model, eventID: target.eventID, day: target.day, prefill: target.prefill)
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

    // MARK: Quick add (web .cal-quickadd-row)

    private var quickAddRow: some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(p.accent)
            TextField("Quick add — return home to Ithaca 1pm tmrw ↩", text: $quickAdd)
                .textFieldStyle(.plain).font(.ody(11))
                .onSubmit { Task { await submitQuickAdd() } }
                .onExitCommand { quickAdd = "" }
                .disabled(parsing)
            if parsing { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(Color.mix(p.fg, p.bg, 0.04), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }

    /// POST /api/calendar/quick-parse, then the event form opens pre-filled to check.
    private func submitQuickAdd() async {
        let text = quickAdd.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !parsing else { return }
        parsing = true
        defer { parsing = false }
        do {
            let parsed = try await model.client.quickParseCalendarEvent(text)
            let form = EventForm(quick: parsed, fallbackDay: cal.date(cal.selectedDay ?? cal.today))
            editor = EditorTarget(eventID: nil, day: form.start, prefill: form)
            quickAdd = ""
        } catch {
            notice = "Quick add: \(AppModel.describe(error))"
        }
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
        case .month: MonthGrid(cal: cal, open: openEvent, move: moveToDay, delete: { confirmDelete = $0 })
        case .week: TimeGrid(cal: cal, days: cal.days(from: cal.range.start, count: 7), hourHeight: $hourHeight,
                             open: openEvent, create: newEvent, retime: retime, createRange: newRange, delete: { confirmDelete = $0 })
        case .day: TimeGrid(cal: cal, days: [cal.anchor], hourHeight: $hourHeight, open: openEvent, create: newEvent,
                            retime: retime, createRange: newRange, delete: { confirmDelete = $0 })
        case .year: YearGrid(cal: cal)
        case .agenda: AgendaList(cal: cal, open: openEvent, delete: { confirmDelete = $0 })
        }
    }

    // MARK: Actions

    private func openEvent(_ e: CalendarEvent) {
        editor = EditorTarget(eventID: e.uid, day: cal.date(e.allDay ? e.dtstart : e.startLocal(calendar: cal.cal).day))
    }

    /// A day, or (from a clicked week/day slot) a start time: then an hour from there.
    private func newEvent(_ day: Date) {
        let timed = day != cal.cal.startOfDay(for: day)
        editor = EditorTarget(eventID: nil, day: day, prefill: timed ? EventForm(start: day, end: day.addingTimeInterval(3600)) : nil)
    }

    private func newRange(_ start: Date, _ end: Date) {
        editor = EditorTarget(eventID: nil, day: start, prefill: EventForm(start: start, end: end))
    }

    // MARK: Direct edits with undo (web _calUndoStack, ⌘Z)

    private func retime(_ e: CalendarEvent, _ start: Date?, _ end: Date, _ label: String) {
        setTimes(e.uid, start.map(CalendarEditing.stamp), CalendarEditing.stamp(end),
                 previous: (e.dtstart, e.dtend), label: label)
    }

    /// Month drag-and-drop: same times, another day (web `_shiftDT`).
    private func moveToDay(_ uid: String, _ day: String) {
        guard let e = cal.events.first(where: { $0.uid == uid }) else { return }
        let from = e.allDay ? e.dtstart : e.startLocal(calendar: cal.cal).day
        let diff = cal.cal.dateComponents([.day], from: cal.date(from), to: cal.date(day)).day ?? 0
        guard diff != 0 else { return }
        setTimes(uid, CalendarEditing.shifted(e.dtstart, days: diff, calendar: cal.cal),
                 CalendarEditing.shifted(e.dtend, days: diff, calendar: cal.cal), previous: (e.dtstart, e.dtend), label: "Move Event")
    }

    /// Saves new times and registers the inverse with the window's undo manager,
    /// so ⌘Z (and Edit › Undo / Redo) step back and forth.
    private func setTimes(_ uid: String, _ start: String?, _ end: String?, previous: (String, String), label: String) {
        let client = model.client
        Task {
            do {
                try await client.retimeCalendarEvent(uid: uid, dtstart: start, dtend: end)
                notice = "\(label == "Move Event" ? "Moved" : "Resized") — ⌘Z to undo"
            } catch {
                notice = "Couldn't save: \(AppModel.describe(error))"
                await cal.loadEvents(client)
                return
            }
            await cal.loadEvents(client)
            let now = (start ?? previous.0, end ?? previous.1)
            undoManager?.registerUndo(withTarget: cal) { _ in
                MainActor.assumeIsolated { setTimes(uid, previous.0, previous.1, previous: now, label: label) }
            }
            undoManager?.setActionName(label)
        }
    }

    static func isRecurring(_ e: CalendarEvent) -> Bool {
        !(e.rrule ?? "").isEmpty || e.isRecurrence == true || e.uid.contains("::")
    }

    private func delete(_ e: CalendarEvent, occurrenceOnly: Bool) {
        let client = model.client
        Task {
            do {
                try await client.deleteCalendarEvent(uid: e.uid, occurrenceOnly: occurrenceOnly)
                notice = "Deleted \(e.summary)"
            } catch { notice = "Delete failed: \(AppModel.describe(error))" }
            await cal.loadEvents(client)
        }
    }

    /// Another area asked for one event (web `openCalendarTo(uid)`): show its day
    /// in month view and open it.
    private func focusTarget() async {
        guard let uid = focus.target else { return }
        focus.target = nil
        guard let e = try? await CalendarEventEditor.find(uid, near: .now, model.client) else {
            notice = "That event is no longer in the calendar"
            return
        }
        let day = e.allDay ? String(e.dtstart.prefix(10)) : CalendarDay.local(e.dtstart, calendar: cal.cal).day
        cal.show(.month)
        cal.anchor = day
        cal.select(day)
        editor = EditorTarget(eventID: e.uid, day: cal.date(day))
    }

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
