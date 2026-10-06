import OdysseusKit
import SwiftUI

/// Scheduled serves (web: static/js/cookbookSchedule.js + src/cookbook_serve_lifecycle.py):
/// `cookbook_serve` tasks that start a model on chosen days and stop it after the window.
struct CookbookScheduleView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var serves: LoadState<[ScheduledServe]> = .loading
    @State private var servers: [DiagServer] = []
    @State private var cachedModels: [String] = []
    /// The open form: nil = closed, `.some(nil)` = new, `.some(serve)` = editing.
    @State private var editing: ScheduledServe??
    @State private var deleting: ScheduledServe?
    @State private var error: String?

    private var utcOffset: Int { TimeZone.current.secondsFromGMT() / 60 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader("Scheduled serves")
                    Spacer()
                    OdyIconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await load() } }
                    OdyButton("New schedule", prominent: true) { withAnimation(Motion.fast) { editing = .some(nil) } }
                }
                if let editing {
                    ScheduleForm(client: model.client, existing: editing, servers: servers, cachedModels: cachedModels,
                                 utcOffset: utcOffset) { saved in
                        withAnimation(Motion.fast) { self.editing = nil }
                        if saved { Task { await load() } }
                    }
                    .id(editing?.id ?? "new")
                }
                if let error { Text(error).font(.ody(11)).foregroundStyle(theme.palette.accent) }
                Loadable(state: serves, retry: { Task { await load() } }) { serves in
                    if serves.isEmpty {
                        EmptyState(symbol: "calendar.badge.clock", title: "No scheduled serves",
                                   detail: "Schedule a model to start serving at set times on chosen days and stop when the window ends.")
                            .frame(minHeight: 220)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(serves) { serve in row(serve) }
                        }
                    }
                }
                .frame(minHeight: 60)
            }
            .padding(20)
        }
        .task {
            await load()
            async let s = try? model.client.diagnosisServers()
            async let m = try? model.client.diagnosisCachedModels(server: nil)
            servers = await s ?? []
            cachedModels = await m ?? []
        }
        .confirmationDialog("Delete this schedule?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { serve in
            Button("Delete \(serve.name)", role: .destructive) {
                Task {
                    await act { try await model.client.deleteScheduledServe(id: serve.id) }
                }
            }
        } message: { _ in
            Text("The model stops being started on this schedule. A linked calendar event is removed too.")
        }
    }

    private func load() async {
        do { serves = .loaded(try await model.client.scheduledServes()) }
        catch { serves = .failed(AppModel.describe(error)) }
    }

    private func act(_ work: () async throws -> Void) async {
        error = nil
        do { try await work() } catch { self.error = AppModel.describe(error) }
        await load()
    }

    @ViewBuilder private func row(_ serve: ScheduledServe) -> some View {
        let p = theme.palette
        let window = ServeWindow(serve: serve, utcOffset: utcOffset)
        let host = serve.config["host"]?.stringValue ?? ""
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock").font(.system(size: 13)).foregroundStyle(p.accent)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(serve.name).font(.ody(12, .semibold)).lineLimit(1)
                    DiagTag(text: serve.status ?? "active", style: serve.isPaused ? .muted : .accent)
                }
                Text([window.map(Self.summary) ?? (serve.cronExpression ?? serve.schedule ?? ""),
                      host.isEmpty ? "local" : host].joined(separator: "  ·  "))
                    .font(.ody(10)).foregroundStyle(p.muted)
                if let next = Date(diagISO: serve.nextRun), !serve.isPaused {
                    Text("Next start \(next.formatted(.relative(presentation: .named))) · \(next.formatted(date: .abbreviated, time: .shortened))")
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
            }
            Spacer()
            OdyIconButton(symbol: serve.isPaused ? "play.fill" : "pause.fill", label: serve.isPaused ? "Resume schedule" : "Pause schedule") {
                Task { await act { try await model.client.setScheduledServePaused(id: serve.id, paused: !serve.isPaused) } }
            }
            OdyIconButton(symbol: "pencil", label: "Edit schedule") { withAnimation(Motion.fast) { editing = .some(serve) } }
            OdyIconButton(symbol: "trash", label: "Delete schedule") { deleting = serve }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(p.panel, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }

    static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    static func summary(_ w: ServeWindow) -> String {
        let days: String = switch w.days {
        case Set(0..<7): "Every day"
        case [0, 1, 2, 3, 4]: "Weekdays"
        case [5, 6]: "Weekends"
        default: w.days.sorted().map { dayNames[$0] }.joined(separator: ", ")
        }
        return "\(days) · \(clock(w.start))–\(clock(w.end))"
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

/// The inline schedule form (web: .hwfit-schedule-form).
private struct ScheduleForm: View {
    let client: OdysseusClient
    let existing: ScheduledServe?
    let servers: [DiagServer]
    let cachedModels: [String]
    let utcOffset: Int
    let done: (_ saved: Bool) -> Void

    @Environment(ThemeStore.self) private var theme
    @State private var repoID = ""
    @State private var host = ""
    @State private var start = 9 * 60
    @State private var end = 17 * 60
    @State private var days: Set<Int> = [0, 1, 2, 3, 4]
    @State private var mirror = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        let p = theme.palette
        OdyPanel {
            HStack(spacing: 8) {
                Image(systemName: "calendar").foregroundStyle(p.accent)
                Text(existing == nil ? "Schedule serve" : "Edit schedule").font(.ody(12, .semibold))
                Spacer()
                if existing == nil {
                    Toggle("Create event in calendar", isOn: $mirror).toggleStyle(.ody).fixedSize()
                }
            }
            HStack(spacing: 8) {
                OdyField("Model repo, e.g. Qwen/Qwen3-8B", text: $repoID)
                if !cachedModels.isEmpty {
                    Menu {
                        ForEach(cachedModels, id: \.self) { id in Button(id) { repoID = id } }
                    } label: { Image(systemName: "tray.full") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Pick a downloaded model").accessibilityLabel("Pick a downloaded model")
                }
                Picker("Server", selection: $host) {
                    Text("Local").tag("")
                    ForEach(servers) { s in Text(s.label).tag(s.host) }
                }
                .labelsHidden().fixedSize().font(.ody(11))
            }
            HStack(alignment: .bottom, spacing: 14) {
                timeField("From", $start)
                timeField("Until", $end)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Days").font(.ody(10)).foregroundStyle(p.muted)
                    HStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { d in
                            let on = days.contains(d)
                            Button { if on { days.remove(d) } else { days.insert(d) } } label: {
                                Text(CookbookScheduleView.dayNames[d]).font(.ody(10, on ? .semibold : .regular))
                                    .padding(.horizontal, 7).padding(.vertical, 4)
                                    .foregroundStyle(on ? p.accent : p.fg.opacity(0.7))
                                    .background(on ? p.accent.opacity(0.15) : p.tint(5), in: .rect(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? p.accent.opacity(0.6) : p.border))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                Spacer()
                OdyButton("Cancel") { done(false) }
                OdyButton(saving ? "Saving…" : "Save", prominent: true) { Task { await save() } }.disabled(saving)
            }
            if let error { Text(error).font(.ody(11)).foregroundStyle(p.accent) }
        }
        .onAppear(perform: fill)
    }

    private func timeField(_ label: String, _ minutes: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.ody(10)).foregroundStyle(theme.palette.muted)
            DatePicker(label, selection: Binding(
                get: { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: .now) ?? .now },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0) }
            ), displayedComponents: .hourAndMinute)
            .labelsHidden().datePickerStyle(.field).font(.ody(11))
        }
    }

    private func fill() {
        guard let existing else { return }
        let cfg = existing.config
        repoID = cfg["repo_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? cfg["preset"]?.stringValue ?? ""
        host = cfg["host"]?.stringValue ?? ""
        if let w = ServeWindow(serve: existing, utcOffset: utcOffset) {
            start = w.start; end = w.end; days = w.days
        }
    }

    private func save() async {
        error = nil
        let repo = repoID.trimmingCharacters(in: .whitespaces)
        guard !repo.isEmpty else { error = "Pick a model to serve"; return }
        guard !days.isEmpty else { error = "Pick at least one day"; return }
        saving = true
        defer { saving = false }
        let window = ServeWindow(start: start, end: end, days: days)
        do {
            let saved = try await client.saveScheduledServe(existing: existing, repoID: repo, host: host,
                                                            window: window, utcOffset: utcOffset)
            // Best effort, like the web: the schedule works without its calendar event.
            if mirror, existing == nil { try? await client.mirrorScheduledServe(saved, window: window) }
            done(true)
        } catch { self.error = AppModel.describe(error) }
    }
}
