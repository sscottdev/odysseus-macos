import AppKit
import OdysseusKit
import SwiftUI

/// The email library (static/js/emailLibrary.js `openEmailLibrary`): account
/// chips, folder + filter pickers, chip-bar search, date-grouped mail list with
/// tags, select mode with bulk actions, inline reader, scheduled sends and the
/// settings page. `EmailView` shows it in its Library tab.
struct EmailLibraryView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var store: EmailLibraryStore
    @State private var compose: EmailLibCompose?
    @State private var showSettings = false
    @State private var confirmDelete: EmailLibrary.Message?
    @State private var confirmBulkDelete = false
    @State private var confirmClearReminders = false
    @State private var confirmCancel: EmailLibrary.Scheduled?
    @State private var remindTarget: EmailLibRemindTarget?
    @FocusState private var searchFocused: Bool

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: EmailLibraryStore(client: model.client))
    }

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            header
            accountsRow
            toolbarRow
            searchRow.zIndex(2)
            if store.selectMode { bulkBar }
            Rectangle().fill(p.tint(8)).frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .background(p.bg)
        .overlay(alignment: .bottom) { toastView }
        .task {
            wireWindows()
            await store.start()
        }
        .sheet(item: $compose) { c in
            EmailComposeView(model: model, replyToMessageID: c.uid, forward: c.forward)
                .frame(minWidth: 620, minHeight: 520)
        }
        .sheet(isPresented: $showSettings) {
            EmailLibrarySettingsView(model: model, store: store)
                .frame(minWidth: 560, minHeight: 600)
        }
        .sheet(item: $remindTarget) { t in EmailLibRemindSheet(store: store, target: t) }
        .confirmationDialog("Delete \"\(confirmDelete?.subject.emailLibNonEmpty ?? "(no subject)")\"?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let m = confirmDelete { Task { await store.removeAction(.trash, m, done: "Moved to Trash") } }
            }
        }
        .confirmationDialog("Delete \(store.selected.count) selected email\(store.selected.count == 1 ? "" : "s")?",
                            isPresented: $confirmBulkDelete) {
            Button("Delete", role: .destructive) { Task { await store.bulk("delete") } }
        }
        .confirmationDialog("Permanently delete Odysseus reminder emails?", isPresented: $confirmClearReminders) {
            Button("Delete", role: .destructive) { Task { await store.clearReminders() } }
        }
        .confirmationDialog("Cancel scheduled email \"\(confirmCancel?.subject ?? "")\"?",
                            isPresented: Binding(get: { confirmCancel != nil }, set: { if !$0 { confirmCancel = nil } })) {
            Button("Cancel Send", role: .destructive) { if let s = confirmCancel { Task { await store.cancelScheduled(s) } } }
            Button("Keep", role: .cancel) {}
        }
    }

    // MARK: Header (title badges + stats)

    private var header: some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            if store.awayActive {
                badge("Away", help: "Auto reply is enabled") { showSettings = true }
            } else if store.filter == "unread" {
                badge("Show all", help: "Show all emails") { setFilter("all") }
            } else if store.unreadCount > 0, !store.isScheduled {
                badge(store.unreadCount > 999 ? "999+ unread" : "\(store.unreadCount) unread", help: "Show unread emails") {
                    setFilter("unread")
                }
            }
            Text(statsText).font(.ody(10)).foregroundStyle(p.muted)
            Spacer()
            if store.loading || store.searching { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
    }

    private var statsText: String {
        if store.searching { return "Searching…" }
        if store.isScheduled { return "\(store.scheduled.count) scheduled" }
        if store.searchActive { return "\(store.visible.count) results" }
        return "\(store.total) emails"
    }

    private func badge(_ text: String, help: String, action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            Text(text).font(.ody(10, .semibold)).foregroundStyle(p.accent)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(p.accent.opacity(0.12), in: .capsule)
                .overlay(Capsule().stroke(p.accent.opacity(0.45)))
        }
        .buttonStyle(.plain).help(help)
    }

    // MARK: Accounts strip

    private var accountsRow: some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(store.accounts) { a in
                        let unread = store.accountUnread[a.id] ?? 0
                        HStack(spacing: 5) {
                            if unread > 0 { Circle().fill(p.accent).frame(width: 5, height: 5) }
                            Text(a.label).font(.ody(11, store.accountID == a.id ? .semibold : .regular)).lineLimit(1)
                            if unread > 0 { Text(unread > 999 ? "999+" : "\(unread)").font(.ody(9)).foregroundStyle(p.muted) }
                            Button { Task { await store.setDefault(a.id) } } label: {
                                Image(systemName: a.isDefault == true ? "circle.fill" : "circle")
                                    .font(.system(size: 6, weight: .bold))
                                    .foregroundStyle(a.isDefault == true ? p.accent : p.muted)
                                    .frame(width: 14, height: 14)
                            }
                            .buttonStyle(.plain)
                            .help(a.isDefault == true ? "Default account" : "Set as default")
                            .accessibilityLabel(a.isDefault == true ? "Default account" : "Set \(a.label) as default")
                        }
                        .padding(.leading, 9).padding(.trailing, 4).padding(.vertical, 3)
                        .background(store.accountID == a.id ? p.tint(12) : p.tint(4), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(store.accountID == a.id ? p.accent.opacity(0.5) : p.border))
                        .contentShape(.rect)
                        .onTapGesture { store.switchAccount(a.id) }
                        .help("\(a.fromAddress ?? a.label)\(unread > 0 ? " · \(unread) unread" : "")")
                    }
                }
            }
            EmailLibChip(title: "New", symbol: "envelope") { compose = EmailLibCompose(uid: nil, forward: false) }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
    }

    // MARK: Toolbar (folder, filter, select, refresh, settings, clear)

    private var toolbarRow: some View {
        HStack(spacing: 6) {
            Menu {
                let sorted = EmailLibrary.sortedFolders(store.folders.isEmpty ? ["INBOX"] : store.folders)
                ForEach(sorted.priority, id: \.self) { folderButton($0) }
                if !sorted.priority.isEmpty, !sorted.others.isEmpty { Divider() }
                ForEach(sorted.others, id: \.self) { folderButton($0) }
                Divider()
                folderButton(EmailLibrary.scheduledFolder)
            } label: {
                EmailLibMenuLabel(symbol: "folder", text: EmailLibrary.folderDisplayName(store.folder))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Folder")

            Menu {
                ForEach(EmailLibrary.filters, id: \.value) { f in filterButton(f.value, f.label) }
                Section("Tags") {
                    ForEach(EmailLibrary.tagFilters, id: \.value) { f in filterButton(f.value, f.label) }
                }
            } label: {
                EmailLibMenuLabel(symbol: Self.filterSymbol(store.filter), text: filterLabel)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Filter")

            Spacer(minLength: 4)
            if store.filter == "reminders" {
                EmailLibChip(title: "Clear", symbol: "trash") { confirmClearReminders = true }
                    .help("Permanently delete Odysseus reminder emails")
            }
            EmailLibChip(title: store.selectMode ? "Cancel" : "Select", symbol: "circle.inset.filled",
                         active: store.selectMode) {
                withAnimation(Motion.fast) {
                    store.selectMode.toggle()
                    store.selected = []
                }
            }
            .disabled(store.isScheduled)
            OdyIconButton(symbol: "arrow.clockwise", label: "Refresh") {
                Task {
                    await store.load(force: true)
                    await store.loadFolders()
                    if store.searchActive { await store.runSearch() }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            OdyIconButton(symbol: "gearshape", label: "Email settings") { showSettings = true }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
    }

    private var filterLabel: String {
        (EmailLibrary.filters + EmailLibrary.tagFilters).first { $0.value == store.filter }?.label ?? store.filter
    }

    static func filterSymbol(_ value: String) -> String {
        switch value {
        case "unread": "envelope.badge"
        case "favorites": "bookmark.fill"
        case "undone": "checkmark.circle"
        case "reminders": "bell"
        case "unanswered": "arrowshape.turn.up.left"
        case "pending_30d": "clock"
        case "stale_30d": "hourglass"
        case let v where v.hasPrefix("tag:"): "tag"
        default: "tray"
        }
    }

    private func folderButton(_ f: String) -> some View {
        Button {
            store.folder = f
            store.clearSearch()
            store.contextChanged()
        } label: {
            if f == store.folder { Label(EmailLibrary.folderDisplayName(f), systemImage: "checkmark") } else { Text(EmailLibrary.folderDisplayName(f)) }
        }
    }

    private func filterButton(_ value: String, _ label: String) -> some View {
        Button { setFilter(value) } label: { Label(label, systemImage: value == store.filter ? "checkmark" : Self.filterSymbol(value)) }
    }

    private func setFilter(_ value: String) {
        guard store.filter != value else { return }
        store.filter = value
        if store.isScheduled { store.folder = "INBOX" }
        store.contextChanged()
    }

    // MARK: Search chip bar + inline toggles

    private var searchRow: some View {
        let p = theme.palette
        return HStack(alignment: .top, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(p.accent)
                ForEach(store.pills, id: \.self) { pill in
                    HStack(spacing: 3) {
                        if case .contact = pill { Image(systemName: "person.fill").font(.system(size: 8)) }
                        Text(pill.label).font(.ody(10)).lineLimit(1)
                        Button { store.removePill(pill) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                            .buttonStyle(.plain).accessibilityLabel("Remove \(pill.label)")
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(p.accent.opacity(0.14), in: .rect(cornerRadius: 5))
                }
                TextField("Search by name or text", text: $store.draft)
                    .textFieldStyle(.plain).font(.ody(12))
                    .focused($searchFocused)
                    .onSubmit { store.commitDraft() }
                    .onKeyPress(.delete) {
                        guard store.draft.isEmpty, let last = store.pills.last else { return .ignored }
                        store.removePill(last)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        guard !store.draft.isEmpty || !store.pills.isEmpty else { return .ignored }
                        store.clearSearch()
                        return .handled
                    }
                if !store.pills.isEmpty || !store.draft.isEmpty {
                    Button { store.clearSearch() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8).frame(minHeight: 28)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(searchFocused ? p.accent.opacity(0.6) : p.border))
            .overlay(alignment: .topLeading) { suggestionsPopup.offset(y: 32) }

            toggle("checkmark", "Show only emails not marked as done", on: store.filter == "undone") {
                setFilter(store.filter == "undone" ? "all" : "undone")
            }
            toggle("bell", "Show Odysseus reminder emails", on: store.filter == "reminders") {
                setFilter(store.filter == "reminders" ? "all" : "reminders")
            }
            toggle("paperclip", "Show only emails with attachments", on: store.hasAttachments) {
                store.hasAttachments.toggle()
                store.contextChanged()
            }
            toggle("tag", store.showTags ? "Hide email tags" : "Show email tags", on: store.showTags) { store.showTags.toggle() }
        }
        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 8)
    }

    private func toggle(_ symbol: String, _ help: String, on: Bool, action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .foregroundStyle(on ? p.accent : p.fg.opacity(0.6))
                .frame(width: 28, height: 28)
                .background(on ? p.accent.opacity(0.12) : p.tint(4), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? p.accent.opacity(0.5) : p.border))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    /// `_filterSuggestions`: matching filter options, then contacts/senders.
    @ViewBuilder private var suggestionsPopup: some View {
        let p = theme.palette
        let needle = store.draft.trimmingCharacters(in: .whitespaces).lowercased()
        let filters = needle.isEmpty ? [] : (EmailLibrary.filters + EmailLibrary.tagFilters)
            .filter { $0.value != "all" && $0.label.lowercased().hasPrefix(needle) }
        let people = searchFocused ? store.suggestions(for: needle) : []
        if searchFocused, !filters.isEmpty || !people.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(filters, id: \.value) { f in
                    OdyRow(action: { store.draft = ""; setFilter(f.value) }) {
                        Image(systemName: Self.filterSymbol(f.value)).font(.system(size: 10)).foregroundStyle(p.accent)
                        Text(f.label).font(.ody(11))
                        Spacer()
                        Text("filter").font(.ody(9)).foregroundStyle(p.muted)
                    }
                }
                ForEach(people, id: \.address) { c in
                    OdyRow(action: { store.addContactPill(c) }) {
                        Image(systemName: "person").font(.system(size: 10)).foregroundStyle(p.accent)
                        Text(c.name.isEmpty ? c.address : c.name).font(.ody(11)).lineLimit(1)
                        Spacer()
                        Text(c.address).font(.ody(9)).foregroundStyle(p.muted).lineLimit(1)
                    }
                }
            }
            .padding(4)
            .frame(width: 360)
            .background(p.panel, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            .shadow(color: .black.opacity(0.25), radius: 9, y: 4)
        }
    }

    // MARK: Bulk bar

    private var bulkBar: some View {
        let p = theme.palette
        let allSelected = !store.visible.isEmpty && store.visible.allSatisfy { store.selected.contains($0.uid) }
        return HStack(spacing: 8) {
            Toggle("All", isOn: Binding(get: { allSelected }, set: { _ in store.toggleSelectAll() }))
                .toggleStyle(.checkbox).font(.ody(11))
            Text(store.bulkProgress ?? "\(store.selected.count) Selected").font(.ody(11)).foregroundStyle(p.fg)
            Menu {
                Button("Done", systemImage: "checkmark") { Task { await store.bulk("done") } }
                Button("Mark Read", systemImage: "envelope.open") { Task { await store.bulk("read") } }
                Button("Mark Unread", systemImage: "envelope.badge") { Task { await store.bulk("unread") } }
                Button("Archive", systemImage: "archivebox") { Task { await store.bulk("archive") } }
            } label: {
                EmailLibMenuLabel(symbol: "list.bullet", text: "Actions")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(store.selected.isEmpty || store.bulkProgress != nil)
            EmailLibChip(title: "Delete", symbol: "trash", danger: !store.selected.isEmpty) { confirmBulkDelete = true }
                .disabled(store.selected.isEmpty || store.bulkProgress != nil)
            Spacer()
            OdyIconButton(symbol: "xmark", label: "Cancel selection") {
                withAnimation(Motion.fast) { store.selectMode = false; store.selected = [] }
            }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(store.bulkProgress != nil)
        }
        .padding(.horizontal, 14).padding(.bottom, 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// "Open in new tab/window" and attachment → document open outside this pane.
    private func wireWindows() {
        let model = model, store = store, theme = theme
        store.openDetached = { m, tab in
            OdyWindows.present(m.subject.emailLibNonEmpty ?? "(no subject)", tab: tab, size: CGSize(width: 760, height: 680), theme: theme) {
                EmailLibraryDetachedReader(model: model, store: store, message: m)
            }
        }
        store.openDocument = { id in
            OdyWindows.present("Document", tab: true, size: CGSize(width: 860, height: 720), theme: theme) {
                DocumentEditorView(model: model, documentID: id).background(theme.palette.bg)
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let uid = store.openUID, let m = store.message(uid) {
            EmailLibraryReader(store: store, message: m, compose: { compose = $0 }, remind: { remindTarget = $0 },
                               delete: { confirmDelete = $0 }, openCalendar: { model.feature = .calendar })
                .id(uid)
        } else if store.isScheduled {
            scheduledList
        } else if let err = store.loadError, store.messages.isEmpty {
            VStack(spacing: 10) {
                EmptyState(symbol: "exclamationmark.triangle", title: "Failed to load",
                           detail: "\(err)\nSet up at Settings › Integrations")
                OdyButton("Retry") { Task { await store.load(force: true) } }
            }
            .frame(maxHeight: .infinity)
        } else if store.visible.isEmpty {
            if store.loading || store.searching {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let trulyEmpty = store.filter == "all" && store.pills.isEmpty && store.draft.isEmpty && !store.hasAttachments
                EmptyState(symbol: "face.smiling", title: "No emails",
                           detail: trulyEmpty && store.accounts.isEmpty ? "Set up at Settings › Integrations" : nil)
            }
        } else {
            list
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4, pinnedViews: []) {
                ForEach(store.sections, id: \.label) { section in
                    Text(section.label)
                        .font(.ody(10, .semibold)).foregroundStyle(theme.palette.muted)
                        .padding(.top, 8).padding(.leading, 4)
                    ForEach(section.messages) { m in
                        EmailLibRow(store: store, message: m,
                                    open: { withAnimation(Motion.fast) { store.openUID = m.uid } },
                                    compose: { compose = $0 }, remind: { remindTarget = $0 },
                                    delete: { confirmDelete = $0 }, openCalendar: { model.feature = .calendar })
                    }
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
    }

    private var scheduledList: some View {
        let p = theme.palette
        return Group {
            if store.scheduled.isEmpty {
                if store.loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                    EmptyState(symbol: "clock", title: "No scheduled emails")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.scheduled) { s in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(s.subject?.emailLibNonEmpty ?? "(no subject)").font(.ody(12, .semibold)).lineLimit(1)
                                        let failed = s.status == "failed"
                                        Text(failed ? "FAILED" : "PENDING").font(.ody(9))
                                            .foregroundStyle(failed ? p.accent : p.muted)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(failed ? p.accent : p.border))
                                    }
                                    Text("To: \(s.to?.emailLibNonEmpty ?? "(no recipient)") · Sends \(Self.scheduledDate(s.sendAt))")
                                        .font(.ody(10)).foregroundStyle(p.muted)
                                    if let e = s.error, !e.isEmpty { Text(e).font(.ody(10)).foregroundStyle(p.accent) }
                                }
                                Spacer()
                                OdyIconButton(symbol: "xmark", label: "Cancel scheduled send") { confirmCancel = s }
                            }
                            .padding(10)
                            .background(p.tint(3), in: .rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.7)))
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    static func scheduledDate(_ raw: String?) -> String {
        guard let raw, let d = EmailLibrary.parseDate(raw) else { return raw ?? "" }
        return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    // MARK: Footer + toast

    private var footer: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            HStack {
                if store.loading, !store.messages.isEmpty {
                    Text("Updating...")
                } else if let at = store.updatedAt {
                    Text("Last updated: \(Self.relative(at, now: ctx.date))")
                }
                Spacer()
            }
            .font(.ody(9)).foregroundStyle(theme.palette.muted)
            .padding(.horizontal, 14).frame(height: 20)
        }
    }

    /// `_libRelativeTime`.
    static func relative(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 45 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }

    @ViewBuilder private var toastView: some View {
        let p = theme.palette
        if let t = store.toast {
            Text(t.text).font(.ody(11)).foregroundStyle(p.fg)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(p.panel, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .padding(.bottom, 28)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
        }
    }
}

// MARK: - Row

/// One card in the list (`_createCard`): subject, attachment clip, tags, done
/// check, unread dot, favourite, sender/recipients and date; menu on ⋯ and right-click.
struct EmailLibRow: View {
    let store: EmailLibraryStore
    let message: EmailLibrary.Message
    let open: () -> Void
    let compose: (EmailLibCompose) -> Void
    let remind: (EmailLibRemindTarget) -> Void
    let delete: (EmailLibrary.Message) -> Void
    let openCalendar: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let m = message
        let folder = store.folderFor(m)
        let sent = EmailLibrary.isSent(folder)
        let selected = store.selected.contains(m.uid)
        HStack(alignment: .center, spacing: 8) {
            if store.selectMode {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13)).foregroundStyle(selected ? p.accent : p.muted)
                    .accessibilityLabel(selected ? "Selected" : "Not selected")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(m.subject.emailLibNonEmpty ?? "(no subject)")
                        .font(.ody(12, m.isRead ? .regular : .semibold))
                        .foregroundStyle(m.isAnswered ? p.fg.opacity(0.55) : p.fg)
                        .lineLimit(1)
                        .help(m.cachedSummary ?? "")
                    if m.cachedSummary != nil {
                        Image(systemName: "sparkle").font(.system(size: 8)).foregroundStyle(p.accent.opacity(0.7))
                            .help(m.cachedSummary ?? "").accessibilityLabel("Has AI summary")
                    }
                    if m.hasAttachments {
                        Image(systemName: "paperclip").font(.system(size: 10)).foregroundStyle(p.muted).accessibilityLabel("Has attachments")
                    }
                    if store.showTags { EmailLibTags(message: m, store: store, openCalendar: openCalendar) }
                    if !sent {
                        Button { Task { await store.toggleDone(m) } } label: {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(m.isAnswered ? p.accent : p.fg.opacity(hover ? 0.45 : 0.18))
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.plain)
                        .help(m.isAnswered ? "Mark not done" : "Mark done")
                        .accessibilityLabel(m.isAnswered ? "Mark not done" : "Mark done")
                        if !m.isRead { Circle().fill(p.accent).frame(width: 6, height: 6).accessibilityLabel("Unread") }
                    }
                    if m.isFlagged {
                        Image(systemName: "bookmark.fill").font(.system(size: 10)).foregroundStyle(p.accent).accessibilityLabel("Favorited")
                    }
                }
                HStack(spacing: 4) {
                    if sent { EmailLibTag(text: "Sent", tint: p.muted) }
                    if store.searchActive, !sent { EmailLibTag(text: EmailLibrary.folderDisplayName(folder), tint: p.muted) }
                    if sent { Text("to").foregroundStyle(p.muted) }
                    Text(senderLabel(m, sent: sent)).fontWeight(.semibold).foregroundStyle(p.fg.opacity(0.85)).lineLimit(1)
                    Text("·").foregroundStyle(p.muted)
                    Text(Self.cardDate(m.date)).foregroundStyle(p.muted).lineLimit(1)
                }
                .font(.ody(10))
            }
            Spacer(minLength: 4)
            if !store.selectMode {
                Menu { EmailLibMessageMenu(store: store, message: m, compose: compose, remind: remind, delete: delete, inReader: false, open: open) } label: {
                    Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                        .font(.system(size: 12)).foregroundStyle(p.fg.opacity(hover ? 0.85 : 0.4))
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(selected ? p.accent.opacity(0.1) : (hover ? p.tint(6) : p.tint(2.5)), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? p.accent.opacity(0.5) : p.border.opacity(0.55)))
        .overlay(alignment: .leading) {
            if !m.isRead, !m.isAnswered { RoundedRectangle(cornerRadius: 1).fill(p.accent).frame(width: 2).padding(.vertical, 6) }
        }
        .contentShape(.rect)
        .onHover { hover = $0 }
        .onTapGesture {
            if store.selectMode {
                if selected { store.selected.remove(m.uid) } else { store.selected.insert(m.uid) }
            } else { open() }
        }
        .contextMenu {
            EmailLibMessageMenu(store: store, message: m, compose: compose, remind: remind, delete: delete, inReader: false, open: open)
        }
        .accessibilityElement(children: .contain)
    }

    private func senderLabel(_ m: EmailLibrary.Message, sent: Bool) -> String {
        if sent {
            let names = EmailLibrary.splitRecipients(m.to).map(EmailLibrary.displayName)
            return names.isEmpty ? "(no recipient)" : names.joined(separator: ", ")
        }
        return m.fromName.emailLibNonEmpty ?? m.fromAddress
    }

    static func cardDate(_ raw: String) -> String {
        guard let d = EmailLibrary.parseDate(raw) else { return raw }
        let sameYear = Calendar.current.component(.year, from: d) == Calendar.current.component(.year, from: Date())
        return sameYear ? d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            : d.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
    }
}

// MARK: - Shared menu (card ⋯, right-click and the reader's More)

/// The union of `_showCardMenu` and `_showReaderMoreMenu`.
struct EmailLibMessageMenu: View {
    let store: EmailLibraryStore
    let message: EmailLibrary.Message
    let compose: (EmailLibCompose) -> Void
    let remind: (EmailLibRemindTarget) -> Void
    let delete: (EmailLibrary.Message) -> Void
    let inReader: Bool
    var open: () -> Void = {}

    var body: some View {
        let m = message
        let sent = EmailLibrary.isSent(store.folderFor(m))
        if !inReader {
            Button("Open", systemImage: "envelope.open", action: open)
        }
        if let detach = store.openDetached {
            Button("Open in New Tab", systemImage: "plus.square.on.square") { detach(m, true) }
            Button("Open in New Window", systemImage: "macwindow.badge.plus") { detach(m, false) }
            Divider()
        }
        Button("Reply", systemImage: "arrowshape.turn.up.left") { compose(EmailLibCompose(uid: m.uid, forward: false)) }
        Button("Forward", systemImage: "arrowshape.turn.up.right") { compose(EmailLibCompose(uid: m.uid, forward: true)) }
        Menu("Remind to reply", systemImage: "bell") {
            ForEach(EmailLibRemindTarget.presets(), id: \.label) { preset in
                Button("\(preset.label) · \(preset.sub)") { Task { await store.remind(m, due: preset.date) } }
            }
            Divider()
            Button("Pick date and time…") { remind(EmailLibRemindTarget(message: m, mode: .date)) }
            Button("Note…") { remind(EmailLibRemindTarget(message: m, mode: .note)) }
        }
        Divider()
        Button(m.isRead ? "Mark as Unread" : "Mark as Read", systemImage: m.isRead ? "envelope.badge" : "envelope.open") {
            Task { await store.setRead(m, !m.isRead) }
        }
        if !sent {
            Button(m.isAnswered ? "Not Done" : "Done", systemImage: "checkmark") { Task { await store.toggleDone(m) } }
        }
        Button(m.isFlagged ? "Unfavorite" : "Favorite (pin to top)", systemImage: m.isFlagged ? "bookmark.slash" : "bookmark") {
            Task { await store.toggleFavorite(m) }
        }
        Button("Archive", systemImage: "archivebox") { Task { await store.removeAction(.archive, m, done: "Archived") } }
        Button("Save sender to contacts", systemImage: "person.crop.circle.badge.plus") { Task { await store.saveContact(m) } }
        if !inReader {
            Button("Select", systemImage: "circle.inset.filled") {
                withAnimation(Motion.fast) {
                    store.selectMode = true
                    store.selected.insert(m.uid)
                }
            }
        }
        Divider()
        Button("Move to Spam", systemImage: "xmark.bin") { Task { await store.removeAction(.move("Junk"), m, done: "Moved to Spam") } }
        Button("Delete", systemImage: "trash", role: .destructive) { delete(m) }
        if inReader {
            Button("Delete Permanently", systemImage: "trash.slash", role: .destructive) {
                Task { await store.removeAction(.deletePermanently, m, done: "Deleted permanently") }
            }
        }
    }
}

// MARK: - Tags

struct EmailLibTags: View {
    let message: EmailLibrary.Message
    let store: EmailLibraryStore
    let openCalendar: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var expanded = false

    var body: some View {
        let p = theme.palette
        let tags = EmailLibrary.visibleTags(message)
        let shown = expanded ? tags : Array(tags.prefix(1))
        HStack(spacing: 3) {
            ForEach(shown, id: \.self) { tag in
                Button {
                    if tag == "calendar" {
                        CalendarFocus.shared.target = message.calendarEventUids.first
                        openCalendar()
                    } else {
                        store.filter = "tag:\(tag)"
                        store.contextChanged()
                    }
                } label: { EmailLibTag(text: tag, tint: tag == "urgent" ? p.accent : p.fg.opacity(0.7)) }
                    .buttonStyle(.plain)
                    .help(tag == "calendar" ? "Open calendar event" : "Show \(tag) emails")
            }
            if tags.count > 1 {
                Button { withAnimation(Motion.fast) { expanded.toggle() } } label: {
                    Text(expanded ? "−" : "+\(tags.count - 1)").font(.ody(9)).foregroundStyle(p.muted)
                }
                .buttonStyle(.plain).help(expanded ? "Collapse tags" : "Show all tags")
            }
            if message.isSpamVerdict { EmailLibTag(text: "spam", tint: p.accent) }
        }
    }
}

struct EmailLibTag: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text).font(.ody(9))
            .foregroundStyle(tint)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(tint.opacity(0.1), in: .rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(tint.opacity(0.35)))
    }
}

// MARK: - Small controls

/// Toolbar text button with an icon (web: .memory-toolbar-btn).
struct EmailLibChip: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.isEnabled) private var enabled
    let title: String
    var symbol: String?
    var active = false
    var danger = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .medium)) }
                Text(title).font(.ody(11))
            }
            .foregroundStyle(danger || active ? p.accent : p.fg.opacity(hover ? 1 : 0.75))
            .padding(.horizontal, 9).frame(height: 26)
            .background(active ? p.accent.opacity(0.12) : (hover ? p.tint(8) : p.tint(4)), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? p.accent.opacity(0.5) : p.border))
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct EmailLibMenuLabel: View {
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let text: String
    var body: some View {
        let p = theme.palette
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(p.accent)
            Text(text).font(.ody(11)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(p.muted)
        }
        .foregroundStyle(p.fg)
        .padding(.horizontal, 9).frame(height: 26)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }
}

/// What the compose sheet should open with (`EmailComposeView`'s contract).
struct EmailLibCompose: Identifiable {
    let id = UUID()
    var uid: String?
    var forward: Bool
}

extension String {
    var emailLibNonEmpty: String? { isEmpty ? nil : self }
}
