import AppKit
import OdysseusKit
import SwiftUI

/// Create or edit one event (web: `_showEventForm`, the "bespoke" form in
/// static/js/calendar.js): a big clock hero, the title, then dates, location,
/// repeat, description, reminder, colour and calendar. Present it as a sheet; it
/// dismisses itself after save, delete or cancel.
struct CalendarEventEditor: View {
    let model: AppModel
    var eventID: String? = nil
    var day: Date = .now
    /// Fields for a new event (quick add, a swept range).
    var prefill: EventForm? = nil

    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState<Loaded> = .loading

    struct Loaded {
        var event: CalendarEventDetail?
        var calendars: [CalendarCollection]
    }

    struct NotFound: LocalizedError {
        var errorDescription: String? { "This event no longer exists." }
    }

    var body: some View {
        Loadable(state: state, retry: { Task { await load() } }) { loaded in
            EventFormView(model: model, event: loaded.event, calendars: loaded.calendars,
                          form: loaded.event.map(EventForm.init(event:)) ?? prefill ?? EventForm(day: day)) { dismiss() }
        }
        .overlay(alignment: .topTrailing) {
            OdyIconButton(symbol: "xmark", label: "Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .padding(18)
        }
        .frame(minWidth: 520, idealWidth: 600, minHeight: 600)
        .background(theme.palette.bg)
        .task { await load() }
    }

    private func load() async {
        state = .loading
        let client = model.client
        do {
            let calendars = try await client.calendarCollections()
            var event: CalendarEventDetail?
            if let eventID {
                event = try await Self.find(eventID, near: day, client)
                if event == nil { throw NotFound() }
            }
            state = .loaded(Loaded(event: event, calendars: calendars))
        } catch {
            state = .failed(AppModel.describe(error))
        }
    }

    /// There's no GET-one route, so look the event up around `day`, then widely.
    static func find(_ uid: String, near day: Date, _ client: OdysseusClient) async throws -> CalendarEventDetail? {
        for days in [2, 400] {
            let from = EventForm.day.string(from: day.addingTimeInterval(Double(-days) * 86400))
            let to = EventForm.day.string(from: day.addingTimeInterval(Double(days) * 86400))
            let events = try await client.calendarEventDetails(start: from, end: to)
            if let hit = events.first(where: { $0.uid == uid }) ?? events.first(where: { $0.uid.hasPrefix(uid + "::") }) {
                return hit
            }
        }
        return nil
    }
}

private struct EventFormView: View {
    let model: AppModel
    let event: CalendarEventDetail?
    let calendars: [CalendarCollection]
    @State var form: EventForm
    let close: () -> Void

    @Environment(ThemeStore.self) private var theme
    @State private var error: String?
    @State private var saving = false
    @State private var confirmDelete = false

    private var isEdit: Bool { event != nil }
    private var isOccurrence: Bool { event?.uid.contains("::") == true }
    private var isRecurring: Bool { isOccurrence || !(event?.rrule ?? "").isEmpty }
    private var cookbookTaskID: String? {
        form.description.firstMatch(of: /cookbook_task_id:\s*([A-Za-z0-9_-]+)/).map { String($0.1) }
    }

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(spacing: 14) {
                hero
                titleField
                details
                if let error {
                    Text(error).font(.ody(11)).foregroundStyle(p.accent).frame(maxWidth: .infinity, alignment: .leading)
                }
                actions
            }
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 14)
            .background(p.bg, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(tintColor.map { Color.mix($0, p.border, 0.35) } ?? p.border))
            .padding(12)
        }
        .onAppear {
            if form.calendarHref == nil { form.calendarHref = calendars.first?.href }
        }
        .task { await CalendarReminders.sync(model.client) }
        .confirmationDialog(isRecurring ? "Delete recurring event" : "Delete \(quotedName)?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            if isRecurring {
                if isOccurrence { Button("This event only", role: .destructive) { delete(occurrenceOnly: true) } }
                Button("All recurring events", role: .destructive) { delete(occurrenceOnly: false) }
            } else {
                Button("Delete", role: .destructive) { delete(occurrenceOnly: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if isRecurring { Text("Delete \(quotedName)?") }
        }
    }

    private var quotedName: String { form.summary.isEmpty ? "this event" : "\"\(form.summary)\"" }

    /// The chosen per-event colour, used to tint the card like the web's `--ev-color`.
    private var tintColor: Color? {
        form.color.hasPrefix("#") ? Color(stringLiteral: form.color) : nil
    }

    // MARK: Hero (web: .cal-form-today, .cal-hero)

    private var hero: some View {
        let p = theme.palette
        return VStack(spacing: 4) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text("Today is \(context.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())) · \(context.date.formatted(date: .omitted, time: .shortened))")
                    .font(.ody(11)).tracking(0.9).textCase(.uppercase).foregroundStyle(p.muted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if form.allDay {
                    Text("All day").font(.system(size: 44, weight: .ultraLight, design: .monospaced))
                } else {
                    Text(clockFace).font(.system(size: 56, weight: .ultraLight, design: .monospaced)).monospacedDigit()
                    if let ampm = clockAMPM { Text(ampm).font(.ody(14)).tracking(1.6).foregroundStyle(p.muted) }
                }
            }
            .foregroundStyle(p.fg)
            .padding(.top, 6)
            .accessibilityLabel(form.allDay ? "All day" : form.start.formatted(date: .omitted, time: .shortened))
            Text(form.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()))
                .font(.ody(16)).tracking(0.6).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
    }

    private var uses12Hour: Bool {
        DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true
    }

    private var clockFace: String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: form.start)
        var h = c.hour ?? 0
        if uses12Hour { h = (h + 11) % 12 + 1 }
        return String(format: "%02d : %02d", h, c.minute ?? 0)
    }

    private var clockAMPM: String? {
        guard uses12Hour else { return nil }
        return (Calendar.current.component(.hour, from: form.start) < 12) ? "AM" : "PM"
    }

    // MARK: Title (web: .cal-hero-title)

    private var titleField: some View {
        let p = theme.palette
        return VStack(spacing: 0) {
            TextField(isEdit ? "Event title" : "What’s happening?", text: $form.summary)
                .textFieldStyle(.plain)
                .font(.ody(18))
                .padding(.vertical, 10)
                .onChange(of: form.summary) { form.applyTitleTime() }
            Rectangle().fill(tintColor.map { Color.mix($0, p.border, 0.35) } ?? p.border).frame(height: 1)
        }
    }

    // MARK: Details (web: .cal-form-details)

    private var details: some View {
        let p = theme.palette
        let components: DatePickerComponents = form.allDay ? [.date] : [.date, .hourAndMinute]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                DatePicker("Starts", selection: Binding(get: { form.start }, set: { form.moveStart(to: $0) }),
                           displayedComponents: components)
                    .labelsHidden()
                Text("to").font(.ody(12)).foregroundStyle(p.muted)
                DatePicker("Ends", selection: $form.end, in: form.start..., displayedComponents: components)
                    .labelsHidden()
                Spacer(minLength: 8)
                Toggle("All day", isOn: $form.allDay).toggleStyle(.ody).fixedSize()
            }
            .datePickerStyle(.field)
            .font(.ody(12))

            HStack(spacing: 6) {
                OdyField("Location", text: $form.location)
                OdyIconButton(symbol: "mappin.and.ellipse", label: "Open in Maps") { openInMaps() }
                    .disabled(form.location.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            menu("Repeat", selection: $form.rrule, choices: repeatChoices)

            OdyTextArea("Description", text: $form.description, minHeight: 56)

            if let taskID = cookbookTaskID {
                HStack(spacing: 8) {
                    OdyButton("Open in Tasks") { close(); model.feature = .tasks }
                        .help("Cookbook task \(taskID)")
                    Text("Linked to a Cookbook scheduled task").font(.ody(11)).foregroundStyle(p.muted)
                }
            }

            HStack(spacing: 8) {
                Label("Reminder", systemImage: "bell")
                    .font(.ody(11)).foregroundStyle(p.muted)
                    .symbolRenderingMode(.monochrome)
                Picker("Reminder", selection: $form.reminder) {
                    ForEach(EventForm.reminderChoices, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden().pickerStyle(.menu).font(.ody(12))
                if form.reminder == .exact {
                    DatePicker("Remind at", selection: $form.exactReminder).labelsHidden().datePickerStyle(.field)
                }
            }

            HStack(spacing: 8) {
                Text("Color").font(.ody(11)).foregroundStyle(p.muted)
                ForEach(EventForm.colors, id: \.self) { hex in colorDot(hex) }
            }

            if !isEdit && calendars.count > 1 {
                Picker("Calendar", selection: $form.calendarHref) {
                    ForEach(calendars) { cal in
                        Label {
                            Text(cal.name)
                        } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(cal.color.map { Color(stringLiteral: $0) } ?? p.accent)
                        }
                        .tag(Optional(cal.href))
                    }
                }
                .pickerStyle(.menu).font(.ody(12))
            }
        }
    }

    /// Unknown rules from CalDAV/imports stay selectable so saving doesn't drop them.
    private var repeatChoices: [(String, String)] {
        let known = EventForm.repeatChoices
        return known.contains(where: { $0.0 == form.rrule }) ? known : known + [(form.rrule, "Custom (\(form.rrule))")]
    }

    private func menu(_ title: String, selection: Binding<String>, choices: [(String, String)]) -> some View {
        Picker(title, selection: selection) {
            ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden().pickerStyle(.menu).font(.ody(12))
    }

    private func colorDot(_ hex: String) -> some View {
        let p = theme.palette
        let active = form.color == hex
        return Button { form.color = hex } label: {
            Circle()
                .fill(hex.isEmpty ? p.border : Color(stringLiteral: hex))
                .frame(width: 16, height: 16)
                .overlay(Circle().stroke(active ? p.fg : .clear, lineWidth: 1.5).padding(-3))
        }
        .buttonStyle(.plain)
        .help(hex.isEmpty ? "Calendar colour" : hex)
        .accessibilityLabel(hex.isEmpty ? "Calendar colour" : "Colour \(hex)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: Actions (web: .cal-form-actions)

    private var actions: some View {
        HStack(spacing: 8) {
            if isEdit {
                OdyButton("Delete") { confirmDelete = true }
            }
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            OdyButton("Cancel", action: close)
            OdyButton(isEdit ? "Save" : "Create", prominent: true) { save() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving)
        }
        .padding(.top, 4)
    }

    private func openInMaps() {
        var parts = URLComponents(string: "maps://")!
        parts.queryItems = [URLQueryItem(name: "q", value: form.location.trimmingCharacters(in: .whitespaces))]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }

    private func save() {
        form.applyTitleTime()
        let draft: CalendarEventDraft
        switch form.draft() {
        case .failure(let e): error = e.message; return
        case .success(let d): draft = d
        }
        error = nil
        saving = true
        let client = model.client
        let form = form
        let uid = event?.uid
        Task {
            defer { saving = false }
            do {
                if let uid { try await client.updateCalendarEvent(uid: uid, draft) }
                else { try await client.createCalendarEvent(draft) }
                if let due = form.reminderDate, due > .now {
                    let note = try await client.createCalendarReminder(summary: draft.summary, text: Self.reminderText(form, draft),
                                                                       due: due)
                    await CalendarReminders.schedule(note)
                }
                close()
            } catch {
                self.error = "Failed to save: \(AppModel.describe(error))"
            }
        }
    }

    /// Web: "Summary @ Location — Tue, Oct 6, 9:00 AM".
    static func reminderText(_ form: EventForm, _ draft: CalendarEventDraft) -> String {
        let when = form.allDay
            ? form.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            : form.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        let loc = draft.location.isEmpty ? "" : " @ \(draft.location)"
        return "\(draft.summary)\(loc) — \(when)"
    }

    private func delete(occurrenceOnly: Bool) {
        guard let uid = event?.uid else { return }
        let client = model.client
        saving = true
        Task {
            defer { saving = false }
            do {
                try await client.deleteCalendarEvent(uid: uid, occurrenceOnly: occurrenceOnly)
                close()
            } catch {
                self.error = "Failed to delete: \(AppModel.describe(error))"
            }
        }
    }
}
