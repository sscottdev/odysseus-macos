import AppKit
import OdysseusKit
import SwiftUI

/// The editor's working copy (tasks.js `_showForm` fields). Built from a task, a
/// preset, or an AI draft; `payload()` mirrors the web's save handler.
struct TaskEditorState: Identifiable {
    let id = UUID()
    var taskID: String?
    var webhookURL: URL?

    var name = ""
    var taskType = "llm"
    var prompt = ""
    var persona = ""
    var action = ""
    var emailActionAccount = ""
    var urgentPrompt = ""
    var triggerType = "schedule"
    var schedule = "daily"
    var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now) ?? .now
    var weekday = 0
    var monthDay = 1
    var date = Date.now
    var cron = ""
    var event = ""
    var triggerCount = 5
    var output = "session"
    var emailTo = ""
    var emailAccount = ""
    var modelKey = ""
    var chain = ""
    var notifications = true

    init(draft d: TaskDraft, taskID: String? = nil, webhookURL: URL? = nil) {
        self.taskID = taskID
        self.webhookURL = webhookURL
        name = d.name ?? ""
        taskType = d.taskType ?? "llm"
        prompt = d.prompt ?? ""
        persona = (d.characterId ?? "").lowercased()
        action = d.action ?? ""
        if taskType == "action" { emailActionAccount = Self.promptConfig(prompt)["account_id"] ?? "" }
        triggerType = d.triggerType ?? "schedule"
        schedule = d.schedule ?? "daily"
        if let st = d.scheduledTime {
            let (h, m) = TaskSchedule.local(fromUTC: st)
            time = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now) ?? time
        }
        weekday = min(max(d.scheduledDay ?? 0, 0), 6)
        monthDay = min(max(d.scheduledDay ?? 1, 1), 31)
        if let raw = d.scheduledDate {
            // The AI draft sends local "YYYY-MM-DDTHH:MM"; stored tasks send UTC ISO.
            let local = DateFormatter()
            local.dateFormat = "yyyy-MM-dd'T'HH:mm"
            date = local.date(from: raw) ?? TaskSchedule.date(raw) ?? .now
        }
        cron = d.cronExpression ?? ""
        event = d.triggerEvent ?? ""
        triggerCount = d.triggerCount ?? 5
        if let email = EmailOutputTarget(parsing: d.outputTarget) {
            output = "email"; emailTo = email.to; emailAccount = email.accountID
        } else {
            output = d.outputTarget ?? "session"
        }
        if let u = d.endpointUrl, let m = d.model, !u.isEmpty, !m.isEmpty { modelKey = "\(u)::\(m)" }
        chain = d.thenTaskId ?? ""
        notifications = d.notificationsEnabled ?? true
    }

    var validationError: String? {
        if taskType == "action" { return action.isEmpty ? "Select an action" : nil }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Prompt is required" }
        if triggerType == "schedule", schedule == "cron", cron.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Cron expression is required"
        }
        if triggerType == "event", event.isEmpty { return "Select an event" }
        return nil
    }

    func payload(now: Date = .now) -> TaskDraft {
        var p = TaskDraft()
        p.taskType = taskType
        p.triggerType = triggerType
        p.outputTarget = output == "email" ? EmailOutputTarget(to: emailTo, accountID: emailAccount).encoded : output
        let n = name.trimmingCharacters(in: .whitespaces)
        p.name = n.isEmpty ? nil : n
        if let r = modelKey.range(of: "::"), r.lowerBound > modelKey.startIndex {
            p.endpointUrl = String(modelKey[..<r.lowerBound])
            p.model = String(modelKey[r.upperBound...])
        } else {
            p.endpointUrl = ""  // explicit clear: back to the session default
            p.model = ""
        }
        p.thenTaskId = chain
        p.notificationsEnabled = notifications
        if taskType == "llm" || taskType == "research" {
            p.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            p.characterId = persona
        } else {
            p.characterId = ""
            p.action = action
            if TaskStyle.emailAccountActions.contains(action) {
                p.prompt = emailActionAccount.isEmpty ? ""
                    : (try? String(decoding: JSONEncoder().encode(["account_id": emailActionAccount]), as: UTF8.self)) ?? ""
            }
        }
        switch triggerType {
        case "schedule":
            p.schedule = schedule
            if schedule == "cron" {
                p.cronExpression = cron.trimmingCharacters(in: .whitespaces)
            } else {
                let cal = Calendar.current
                let h = cal.component(.hour, from: time), m = cal.component(.minute, from: time)
                p.scheduledTime = TaskSchedule.utc(hour: h, minute: m, on: now)
                if schedule == "weekly" { p.scheduledDay = weekday }
                if schedule == "monthly" { p.scheduledDay = monthDay }
                if schedule == "once", let at = cal.date(bySettingHour: h, minute: m, second: 0, of: date) {
                    p.scheduledDate = at.formatted(.iso8601)
                }
            }
        case "event":
            p.triggerEvent = event
            p.triggerCount = triggerCount
        default: break  // webhook: the server makes the token
        }
        return p
    }

    /// tasks.js `_taskPromptConfig`: an action task's prompt is JSON or key=value lines.
    static func promptConfig(_ raw: String) -> [String: String] {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            return obj.compactMapValues { $0 as? String }
        }
        var cfg: [String: String] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "="), eq != line.startIndex else { continue }
            cfg[line[..<eq].trimmingCharacters(in: .whitespaces)] = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }
        return cfg
    }
}

// MARK: - Editor

struct TaskEditorView: View {
    @Environment(ThemeStore.self) private var theme
    let store: TasksStore
    let model: AppModel
    @State private var state: TaskEditorState
    @State private var saving = false

    init(store: TasksStore, model: AppModel, state: TaskEditorState) {
        self.store = store
        self.model = model
        _state = State(initialValue: state)
    }

    private static let personas = [("", "Default (no persona)"), ("socrates", "Socrates"), ("razor", "Razor"),
                                   ("nietzsche", "Nietzsche"), ("spark", "Spark"), ("odysseus", "Odysseus")]

    var body: some View {
        let p = theme.palette
        let editing = state.taskID != nil
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text(editing ? "Edit Task" : "New Task").font(.odySans(15, .semibold))
                Text(editing ? "Update this task’s schedule, prompt, and output."
                     : "Configure a prompt, research, or action to run automatically.")
                    .font(.ody(11)).foregroundStyle(p.muted).padding(.bottom, 4)

                FormLabel("Name")
                OdyField(editing ? "" : "Auto-generated if blank", text: $state.name)

                FormLabel("Type")
                TaskSegment(selection: $state.taskType, options: [
                    ("llm", "Prompt", "bubble.left"), ("research", "Research", "magnifyingglass"), ("action", "Action", "bolt"),
                ])
                typeOptions

                FormLabel("Trigger")
                TaskSegment(selection: $state.triggerType, options: [
                    ("schedule", "Schedule", "clock"), ("event", "Event", "bell"), ("webhook", "Webhook", "link"),
                ])
                triggerOptions

                FormLabel("Output")
                outputPicker

                FormLabel("Model", hint: "optional — overrides session default")
                modelPicker

                FormLabel("Chain")
                Picker("Chain", selection: $state.chain) {
                    Text("None").tag("")
                    ForEach(store.list.filter { $0.id != state.taskID }) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().pickerStyle(.menu)

                Toggle(isOn: $state.notifications) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Notifications").font(.ody(12, .semibold))
                        Text("Silence completion alerts for chatty cron jobs.").font(.ody(10)).foregroundStyle(p.muted)
                    }
                }
                .toggleStyle(.ody).padding(.top, 12)

                HStack(spacing: 8) {
                    Spacer()
                    OdyButton("Cancel") { store.tab = .tasks }.accessibilityLabel("Cancel")
                    OdyButton(saving ? "Saving…" : (editing ? "Save" : "Create"), prominent: true) {
                        Task { await save() }
                    }
                    .disabled(saving)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel(editing ? "Save" : "Create")
                }
                .padding(.top, 14).padding(.bottom, 20)
            }
            .font(.ody(12))
            .frame(maxWidth: 560, alignment: .leading)
        }
        .onExitCommand { store.editor = nil }
        .task {
            if state.action.isEmpty { state.action = store.actions.first?.name ?? "" }
            if state.event.isEmpty { state.event = store.events.first?.name ?? "" }
        }
        .task(id: state.action) {
            guard state.taskType == "action", state.action == "check_email_urgency" else { return }
            if state.urgentPrompt.isEmpty { state.urgentPrompt = (try? await store.client.urgentEmailPrompt()) ?? "" }
            if state.taskID == nil { state.notifications = false }
        }
    }

    @ViewBuilder private var typeOptions: some View {
        if state.taskType == "action" {
            FormLabel("Action")
            Picker("Action", selection: $state.action) {
                if store.actions.isEmpty { Text("Loading…").tag("") }
                ForEach(store.actions, id: \.name) { Text("\($0.name) — \($0.description)").tag($0.name) }
            }
            .labelsHidden().pickerStyle(.menu)
            if TaskStyle.emailAccountActions.contains(state.action) {
                FormLabel("Email account")
                Picker("Email account", selection: $state.emailActionAccount) {
                    Text("All accounts").tag("")
                    ForEach(store.emailAccounts) { Text($0.label + ($0.isDefault == true ? " (default)" : "")).tag($0.id) }
                }
                .labelsHidden().pickerStyle(.menu)
            }
            if state.action == "check_email_urgency" {
                FormLabel("Email triage rules")
                OdyTextArea("What should count as urgent? e.g. deadlines, blockers, people waiting outside.",
                            text: $state.urgentPrompt)
                Text("Pause/resume and schedule are controlled by this task. Urgent/reply-soon emails use your reminder settings.")
                    .font(.ody(10)).foregroundStyle(theme.palette.muted)
            }
        } else {
            FormLabel(state.taskType == "research" ? "Research question" : "Prompt")
            OdyTextArea(state.taskType == "research" ? "What should be researched?" : "What should the AI do?",
                        text: $state.prompt)
            FormLabel("Persona", hint: "optional — biases the output voice")
            Picker("Persona", selection: $state.persona) {
                ForEach(Self.personas, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden().pickerStyle(.menu)
        }
    }

    @ViewBuilder private var triggerOptions: some View {
        let p = theme.palette
        switch state.triggerType {
        case "schedule":
            FormLabel("Frequency")
            Picker("Frequency", selection: $state.schedule) {
                Text("Daily").tag("daily"); Text("Weekly").tag("weekly"); Text("Monthly").tag("monthly")
                Text("Once").tag("once"); Text("Cron").tag("cron")
            }
            .labelsHidden().pickerStyle(.menu)
            switch state.schedule {
            case "weekly":
                FormLabel("Day of week")
                Picker("Day of week", selection: $state.weekday) {
                    ForEach(0..<7, id: \.self) { Text(TaskStyle.daysOfWeek[$0]).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu)
            case "monthly":
                FormLabel("Day of month")
                Stepper(value: $state.monthDay, in: 1...31) { Text("\(state.monthDay)").font(.ody(12)) }
            case "once":
                FormLabel("Date")
                DatePicker("Date", selection: $state.date, displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.field)
            case "cron":
                FormLabel("Cron expression")
                OdyField("*/30 * * * *", text: $state.cron)
                Text("min hour day month weekday — e.g. \"0 */2 * * *\" = every 2 hours")
                    .font(.ody(10)).foregroundStyle(p.fg.opacity(0.4))
            default: EmptyView()
            }
            if state.schedule != "cron" {
                FormLabel("Time")
                DatePicker("Time", selection: $state.time, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.field)
            }
        case "event":
            FormLabel("Event")
            Picker("Event", selection: $state.event) {
                if store.events.isEmpty { Text("Loading…").tag("") }
                ForEach(store.events, id: \.name) { Text("\($0.name) — \($0.description)").tag($0.name) }
            }
            .labelsHidden().pickerStyle(.menu)
            FormLabel("Every N occurrences")
            Stepper(value: $state.triggerCount, in: 1...1000) { Text("\(state.triggerCount)").font(.ody(12)) }
        default:
            if let url = state.webhookURL {
                FormLabel("Webhook URL")
                HStack(spacing: 4) {
                    Text(url.absoluteString).font(.ody(11)).opacity(0.8).textSelection(.enabled).lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(p.bg, in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    OdyButton("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        store.flash("Copied")
                    }
                }
                Text("POST this URL from any external service to trigger the task. No auth needed.")
                    .font(.ody(10)).foregroundStyle(p.fg.opacity(0.4))
            } else {
                Text("Webhook URL will be generated when the task is saved.")
                    .font(.ody(11)).foregroundStyle(p.muted).padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var outputPicker: some View {
        let targets = store.outputTargets.isEmpty ? [("session", "Session")] : store.outputTargets.map { ($0.value, $0.label) }
        Picker("Output", selection: $state.output) {
            ForEach(targets, id: \.0) { Text($0.1).tag($0.0) }
            if !targets.contains(where: { $0.0 == state.output }) {
                Text(state.output.contains("@") ? "Email: \(state.output)" : state.output).tag(state.output)
            }
        }
        .labelsHidden().pickerStyle(.menu)
        if state.output == "email" {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    FormLabel("From")
                    Picker("From", selection: $state.emailAccount) {
                        Text("Default sending account").tag("")
                        ForEach(store.emailAccounts) { Text($0.label + ($0.isDefault == true ? " (default)" : "")).tag($0.id) }
                    }
                    .labelsHidden().pickerStyle(.menu)
                }
                VStack(alignment: .leading, spacing: 2) {
                    FormLabel("To")
                    OdyField("Me / selected account", text: $state.emailTo)
                }
            }
            Text("Leave To blank to send to the selected account’s own address.")
                .font(.ody(10)).foregroundStyle(theme.palette.muted)
        }
    }

    @ViewBuilder private var modelPicker: some View {
        let groups = model.endpoints.filter { ($0.modelType ?? "llm") == "llm" && $0.offline != true && !$0.models.isEmpty }
        Picker("Model", selection: $state.modelKey) {
            Text("Use session default").tag("")
            ForEach(groups) { ep in
                Section(ep.endpointName ?? ep.url) {
                    ForEach(ep.models + (ep.modelsExtra ?? []), id: \.self) { Text($0).tag("\(ep.url)::\($0)") }
                }
            }
            let listed = groups.contains { ep in (ep.models + (ep.modelsExtra ?? [])).contains { "\(ep.url)::\($0)" == state.modelKey } }
            if !state.modelKey.isEmpty && !listed {
                Text("\(state.modelKey.components(separatedBy: "::").last ?? "") (unlisted endpoint)").tag(state.modelKey)
            }
        }
        .labelsHidden().pickerStyle(.menu)
    }

    private func save() async {
        if let message = state.validationError { store.flash(message, error: true); return }
        saving = true
        defer { saving = false }
        if state.taskType == "action", state.action == "check_email_urgency" {
            try? await store.client.setUrgentEmailPrompt(state.urgentPrompt)  // admin-only; the web ignores failures too
        }
        do {
            if let id = state.taskID {
                _ = try await store.client.updateTask(id: id, state.payload())
                store.flash("Task updated")
            } else {
                _ = try await store.client.createTask(state.payload())
                store.flash("Task created")
            }
            store.tab = .tasks
            await store.refresh()
        } catch {
            store.flash(AppModel.describe(error), error: true)
        }
    }
}

/// Form label (web: .task-form-label) with an optional muted hint.
private struct FormLabel: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    var hint: String?
    init(_ text: String, hint: String? = nil) { self.text = text; self.hint = hint }

    var body: some View {
        HStack(spacing: 4) {
            Text(text).font(.ody(11, .semibold))
            if let hint { Text("(\(hint))").font(.ody(10)).foregroundStyle(theme.palette.muted) }
        }
        .padding(.top, 10)
    }
}

/// Icon + label toggle row (web: .task-form-toggle / .task-toggle-btn).
struct TaskSegment: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var selection: String
    let options: [(value: String, label: String, symbol: String)]

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            ForEach(options, id: \.value) { o in
                let on = selection == o.value
                Button { withAnimation(Motion.fast) { selection = o.value } } label: {
                    Label(o.label, systemImage: o.symbol)
                        .font(.ody(11, on ? .semibold : .regular))
                        .foregroundStyle(on ? p.accent : p.fg.opacity(0.75))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(on ? p.accent.opacity(0.14) : p.tint(5), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? p.accent.opacity(0.5) : p.border.opacity(0.7)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(o.label)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

// MARK: - Add tab (presets + AI draft)

struct TaskPresetView: View {
    @Environment(ThemeStore.self) private var theme
    let store: TasksStore
    @State private var text = ""
    @State private var drafting = false

    private static let presets: [(label: String, desc: String, kind: String, trigger: String)] = [
        ("Prompt on schedule", "Run a prompt daily, weekly, etc.", "llm", "schedule"),
        ("Prompt on event", "Trigger every N sessions or messages", "llm", "event"),
        ("Research on schedule", "Run deep research on a topic", "research", "schedule"),
        ("Research on event", "Run deep research after app events", "research", "event"),
        ("Action on schedule", "Run tidy/cleanup on a timer", "action", "schedule"),
        ("Action on event", "Run tidy/cleanup every N sessions or messages", "action", "event"),
        ("Webhook triggered", "Trigger via external HTTP call", "llm", "webhook"),
    ]

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            Text("Add Task").font(.odySans(15, .semibold))
            Text("Describe a task for the AI to draft, or pick a type below to set one up manually.")
                .font(.ody(11)).foregroundStyle(p.muted)
            HStack(spacing: 6) {
                OdyField("Describe a task — e.g. \"every weekday 7am summarize my unread email\"", text: $text)
                    .onSubmit { Task { await draft() } }
                OdyButton(drafting ? "Drafting…" : "✦ Draft with AI", prominent: true) { Task { await draft() } }
                    .disabled(drafting)
                    .accessibilityLabel("Draft with AI")
            }
            .padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Self.presets, id: \.label) { preset in
                        OdyRow(action: {
                            var d = TaskDraft()
                            d.taskType = preset.kind
                            d.triggerType = preset.trigger
                            store.editor = TaskEditorState(draft: d)
                        }) {
                            Image(systemName: icon(preset)).font(.system(size: 11)).foregroundStyle(p.fg.opacity(0.45)).frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.label).font(.ody(12, .semibold))
                                Text(preset.desc).font(.ody(10)).foregroundStyle(p.fg.opacity(0.45))
                            }
                        }
                        .accessibilityLabel(preset.label)
                    }
                }
            }
        }
    }

    private func icon(_ p: (label: String, desc: String, kind: String, trigger: String)) -> String {
        if p.kind == "research" { return "magnifyingglass" }
        if p.kind == "action" { return "sparkle" }
        if p.trigger == "webhook" { return "link" }
        if p.trigger == "event" { return "waveform.path.ecg" }
        return "clock"
    }

    private func draft() async {
        let desc = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !desc.isEmpty, !drafting else { return }
        drafting = true
        defer { drafting = false }
        do {
            var d = try await store.client.parseTask(desc)
            // The model answers in local time; the editor expects UTC like stored tasks.
            if let st = d.scheduledTime {
                let parts = st.split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 { d.scheduledTime = TaskSchedule.utc(hour: parts[0], minute: parts[1]) }
            }
            store.editor = TaskEditorState(draft: d)
        } catch {
            store.flash("AI draft failed: \(AppModel.describe(error))", error: true)
        }
    }
}
