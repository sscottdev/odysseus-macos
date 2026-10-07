import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// Web .chat-input-bar: a 16px-radius card up to 800px wide, model picker top
/// right, tools bottom left, Agent/Chat pill and the send button bottom right.
struct Composer: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @FocusState private var focused: Bool
    @State private var slashIndex = 0
    @State private var slashDismissed = false
    @State private var recallIndex = -1
    @State private var pasteMonitor: Any?
    @State private var presetSheet = false
    @State private var picking = false
    @AppStorage(UIVisibility.key) private var visData = Data()

    private var slashRows: [SlashCommands.Row] { slashDismissed ? [] : SlashCommands.matches(model.draft) }
    /// Previous prompts, newest first (composerArrowUpRecall.js).
    private var history: [String] { model.messages.filter { $0.role == .user }.map(\.text).filter { !$0.isEmpty }.reversed() }

    var body: some View {
        @Bindable var model = model
        let p = theme.palette
        // Appearance → Chat Bar, admin feature flags and privileges (app.js:1311-1359, 1494-1516, 2739-2761).
        let vis = SidebarView.visibility(visData)
        let chat = model.chat
        let canAgent = chat.may("can_use_agent")
        let showResearch = vis("research-btn") && model.researchAvailable
        VStack(alignment: .leading, spacing: 8) {
            if !model.pending.isEmpty { AttachStrip(model: model) }
            if VoiceInput.shared.recording {
                HStack(spacing: 6) {
                    Circle().fill(p.accent).frame(width: 7, height: 7)
                    Text(VoiceInput.shared.transcript.isEmpty ? "Listening…" : VoiceInput.shared.transcript)
                        .font(.ody(11)).foregroundStyle(p.muted).lineLimit(2)
                }
            }
            HStack(alignment: .top) {
                TextField("Message Odysseus…", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...10)
                    .focused($focused)
                    .onSubmit { model.submit() }
                    .onKeyPress(.return, phases: .down, action: onReturn)
                    .onKeyPress(.upArrow) { arrow(up: true) }
                    .onKeyPress(.downArrow) { arrow(up: false) }
                    .onKeyPress(.tab) { onTab() }
                    .onKeyPress(.escape) { onEscape() }
                    .onChange(of: model.draft) { old, new in
                        if old.hasPrefix("/") != new.hasPrefix("/") || new.isEmpty { slashDismissed = false }
                        slashIndex = 0
                    }
                    .accessibilityLabel("Message")
                    .padding(.top, 2)
                    .font(.ody(13))
                if model.planMode {
                    Button { model.planMode = false } label: {
                        HStack(spacing: 4) { Text("Plan mode"); Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                            .font(.ody(10, .semibold)).foregroundStyle(p.accent)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(p.accent.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain).help("Plan mode: the agent proposes a checklist before acting. Tab toggles.")
                }
                ModelPicker(model: model)
            }
            HStack(spacing: 12) {
                if vis("overflow-plus-btn") {
                    Menu {
                        if vis("attach-btn") { Button("Attach files…") { picking = true } }
                        if model.mode == .agent {
                            Button("Workspace…") { pickWorkspace() }
                        }
                        if vis("preset-mini-btn") { Button("Persona & prompt…") { presetSheet = true } }
                        if canAgent {
                            Button(model.planMode ? "Plan mode off" : "Plan mode on") { model.planMode.toggle() }
                        }
                        if showResearch {
                            Button(chat.research ? "Deep research off" : "Deep research") { model.setResearch(!chat.research) }
                        }
                        if vis("rag-toggle-btn") {
                            Button(chat.rag ? "Document search (RAG) off" : "Document search (RAG)") { chat.rag.toggle() }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.muted)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More tools")
                }
                if vis("web-toggle-btn"), chat.feature("web_search") {
                    toggle("globe", on: model.webSearch, label: "Web search") {
                        model.webSearch.toggle()
                        if model.webSearch { chat.research = false }
                    }
                }
                if chat.research {
                    Pill(symbol: "doc.text.magnifyingglass", text: "Deep Research",
                         help: "The next message runs deep research. Click to turn off.") { chat.research = false }
                }
                if chat.rag {
                    Pill(symbol: "books.vertical", text: "RAG", help: "Searching your documents. Click to turn off.") { chat.rag = false }
                }
                if model.mode == .agent, vis("bash-toggle-btn"), chat.may("can_use_bash") {
                    toggle("terminal", on: model.allowBash, label: "Shell access") { model.allowBash.toggle() }
                }
                if model.mode == .agent {
                    if let ws = model.workspace {
                        Pill(symbol: "folder", text: (ws as NSString).lastPathComponent,
                             help: "Workspace: \(ws)\nFile tools are confined here; shell commands start here but are not sandboxed and can reach outside it.\nClick to clear.") {
                            model.workspace = nil
                            model.notify("Workspace cleared")
                        }
                    }
                }
                if let preset = model.preset, preset.isActive {
                    Pill(symbol: preset.name.isEmpty ? "syringe" : "person.crop.circle",
                         text: preset.name.isEmpty ? "Prompt" : preset.name, help: "Click to edit; × turns it off") {
                        presetSheet = true
                    } clear: {
                        var off = preset
                        off.enabled = false
                        Task { await model.savePreset(off) }
                    }
                }
                Spacer()
                if vis("mode-toggle"), canAgent { ModePill(mode: $model.mode) }
                SendButton(model: model)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.inputBg, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(model.mode == .agent || model.planMode ? p.accent.opacity(0.55) : p.border,
                                                           style: StrokeStyle(lineWidth: 1, dash: model.mode == .agent ? [5, 4] : [])))
        .overlay(alignment: .topLeading) {
            if !slashRows.isEmpty {
                SlashPopup(rows: slashRows, selected: slashIndex) { insert($0) }
                    .alignmentGuide(.top) { $0[.bottom] + 6 }
            }
        }
        .frame(maxWidth: 800)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { model.addFiles(urls) }
        }
        .sheet(isPresented: $presetSheet) { PresetSheet(model: model) }
        .onAppear {
            focused = true
            installPasteMonitor()
            Task { await SlashCommands.loadSkills(model.client) }
        }
        .onDisappear { if let m = pasteMonitor { NSEvent.removeMonitor(m); pasteMonitor = nil } }
        // Shortcuts (focus_input, tts) bump these ticks; keyboard-shortcuts.js.
        .onChange(of: model.focusComposerTick) { focused = true }
        .onChange(of: model.ttsToggleTick) {
            if let reply = model.messages.last(where: { $0.role == .assistant }) { Speaker.shared.toggle(reply.text) }
        }
    }

    private func toggle(_ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).foregroundStyle(on ? theme.palette.accent : theme.palette.muted) }
            .buttonStyle(.plain).help(label).accessibilityLabel("\(label) \(on ? "on" : "off")")
    }

    // MARK: Keys

    /// Return: accept the highlighted command, Shift+Return adds a line, else submit.
    private func onReturn(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.shift) { model.draft += "\n"; return .handled }
        let rows = slashRows
        if let row = rows[safe: slashIndex] {
            let typed = model.draft.trimmingCharacters(in: .whitespaces).lowercased()
            if typed == row.token || row.aliases.contains(typed) { slashDismissed = true; return .ignored }
            insert(row)
            return .handled
        }
        return .ignored
    }

    private func arrow(up: Bool) -> KeyPress.Result {
        let rows = slashRows
        if !rows.isEmpty {
            slashIndex = (slashIndex + (up ? -1 : 1) + rows.count) % rows.count
            return .handled
        }
        // Recall only from an empty composer or one still holding a recalled prompt.
        let h = history
        let current = model.draft.isEmpty ? -1 : (h.firstIndex(of: model.draft) ?? (recallIndex >= 0 && h[safe: recallIndex] == model.draft ? recallIndex : -2))
        guard current != -2, !h.isEmpty else { return .ignored }
        if up {
            recallIndex = min(current + 1, h.count - 1)
            model.draft = h[recallIndex]
        } else {
            guard current >= 0 else { return .ignored }
            recallIndex = current - 1
            model.draft = recallIndex >= 0 ? h[recallIndex] : ""
        }
        return .handled
    }

    private func onTab() -> KeyPress.Result {
        if let row = slashRows[safe: slashIndex] { insert(row); return .handled }
        model.planMode.toggle()
        model.notify("Plan mode \(model.planMode ? "on" : "off")")
        return .handled
    }

    private func onEscape() -> KeyPress.Result {
        if !slashRows.isEmpty { slashDismissed = true; return .handled }
        if model.isStreaming { model.stopStreaming(); return .handled }
        return .ignored
    }

    private func insert(_ row: SlashCommands.Row) {
        model.draft = row.token + " "
        slashDismissed = false
    }

    private func pickWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use this folder"
        if let ws = model.workspace { panel.directoryURL = URL(filePath: ws) }
        if panel.runModal() == .OK, let url = panel.url { Task { await model.setWorkspace(url.path) } }
    }

    /// ⌘V with files or an image on the pasteboard attaches them (web: app.js:292).
    private func installPasteMonitor() {
        guard pasteMonitor == nil else { return }
        let model = model
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "v" else { return event }
            let pb = NSPasteboard.general
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                model.addFiles(urls)
                return nil
            }
            if pb.string(forType: .string) == nil, let data = pb.data(forType: .png)
                ?? pb.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
                model.addPastedImage(data)
                return nil
            }
            return event
        }
    }
}

struct Pill: View {
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let text: String
    let help: String
    let action: () -> Void
    var clear: (() -> Void)?

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 10))
                    Text(text).font(.ody(10)).lineLimit(1).frame(maxWidth: 120)
                }
            }
            .buttonStyle(.plain)
            if let clear {
                Button(action: clear) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).accessibilityLabel("Turn off \(text)")
            }
        }
        .foregroundStyle(p.accent)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(p.accent.opacity(0.1), in: Capsule())
        .help(help)
    }
}

/// Pending files above the input (fileHandler.js:189-255): image thumbnails, file
/// names, × to remove; 4+ collapse to "N files".
struct AttachStrip: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var expanded = false

    var body: some View {
        let p = theme.palette
        HStack(spacing: 6) {
            if model.pending.count >= 4 && !expanded {
                chip { Button("\(model.pending.count) files") { expanded = true }.buttonStyle(.plain).font(.ody(11)) }
                    remove: { model.pending.removeAll() }
                    .help(model.pending.map(\.name).joined(separator: "\n"))
            } else {
                ForEach(model.pending) { f in
                    chip {
                        if f.isImage, let img = NSImage(contentsOf: f.url) {
                            Image(nsImage: img).resizable().scaledToFill().frame(width: 36, height: 36).clipShape(.rect(cornerRadius: 4))
                        } else {
                            Text(f.name).font(.ody(11)).lineLimit(1).frame(maxWidth: 160)
                        }
                    } remove: { model.pending.removeAll { $0.id == f.id } }
                }
            }
            if model.isStreaming, !model.pending.isEmpty { ProgressView().controlSize(.small) }
        }
        .foregroundStyle(p.fg)
    }

    private func chip(@ViewBuilder _ content: () -> some View, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            content()
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).accessibilityLabel("Remove attachment")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(theme.palette.tint(6), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.palette.border))
    }
}

/// Slash autocomplete popup (slashAutocomplete.js; style.css .slash-autocomplete-popup).
struct SlashPopup: View {
    @Environment(ThemeStore.self) private var theme
    let rows: [SlashCommands.Row]
    let selected: Int
    let pick: (SlashCommands.Row) -> Void

    var body: some View {
        let p = theme.palette
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        if i == 0 || rows[i - 1].category != row.category {
                            Text(row.category.uppercased()).font(.ody(10)).tracking(0.8).foregroundStyle(p.muted)
                                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
                        }
                        Button { pick(row) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(row.token).font(.ody(12, .semibold)).foregroundStyle(p.accent)
                                Text(row.help).font(.ody(12)).foregroundStyle(p.fg.opacity(0.85)).lineLimit(1)
                                Spacer(minLength: 4)
                                if let u = row.usage, u != row.token {
                                    Text(u).font(.ody(10)).foregroundStyle(p.muted.opacity(0.8)).lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(i == selected ? p.accent.opacity(0.14) : .clear)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).id(row.id)
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: selected) { proxy.scrollTo(rows[safe: selected]?.id) }
        }
        .frame(width: 520).frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
        .background(p.panel, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
    }
}

struct ModePill: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var mode: ChatMode
    @Namespace private var pill

    var body: some View {
        let p = theme.palette
        HStack(spacing: 0) {
            ForEach([ChatMode.agent, .chat], id: \.self) { m in
                Button { withAnimation(Motion.spring) { mode = m } } label: {
                    Text(m == .agent ? "Agent" : "Chat")
                        .font(.ody(11, mode == m ? .semibold : .regular))
                        .foregroundStyle(mode == m ? p.fg : p.muted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background {
                            if mode == m {
                                Capsule().fill(p.tint(10)).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .overlay(Capsule().stroke(p.border))
    }
}

/// One button whose role follows state (app.js:3881-4067): mic when empty, send,
/// stop while streaming, queue while streaming with text.
struct SendButton: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    private enum Role { case mic, recording, send, stop, queue }

    private var role: Role {
        let empty = model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if VoiceInput.shared.recording { return .recording }
        if model.isStreaming { return empty ? .stop : .queue }
        return empty && model.pending.isEmpty ? .mic : .send
    }

    var body: some View {
        let p = theme.palette
        let r = role
        let (symbol, label): (String, String) = switch r {
        case .mic: ("mic", "Record voice")
        case .recording: ("stop.circle", "Stop recording")
        case .send: ("arrow.up", "Send")
        case .stop: ("stop.fill", "Stop generation")
        case .queue: ("arrow.up", "Queue message")
        }
        Button {
            switch r {
            case .mic: Task {
                await VoiceInput.shared.start()
                if let e = VoiceInput.shared.error { model.notify(e) }
            }
            case .recording: Task {
                let text = await VoiceInput.shared.stop()
                if text.isEmpty { model.notify("No speech detected") }
                else { model.draft = model.draft.isEmpty ? text : model.draft.trimmingCharacters(in: .whitespaces) + " " + text }
            }
            case .send, .queue: model.submit()
            case .stop: model.stopStreaming()
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(p.sendBg)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .background(p.sendBg.opacity(r == .recording ? 0.35 : 0.22), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.sendBg.opacity(0.7)))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Persona & prompt

/// The custom preset editor (presets.js #custom-preset-modal): a persona with a
/// system prompt, sampling settings, and prefix/suffix injected into each message.
struct PresetSheet: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    @State private var p = CustomPreset()
    @State private var tab = 0
    @State private var templates: [PresetTemplate] = []
    /// The saved persona last loaded into the form (Delete targets it).
    @State private var loaded: PresetTemplate?
    @State private var confirmDelete = false
    @State private var expanding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Persona & prompt").font(.odySans(15, .semibold)).foregroundStyle(theme.palette.accent)
            Picker("", selection: $tab) { Text("Character").tag(0); Text("Inject").tag(1) }
                .pickerStyle(.segmented).labelsHidden()
            if tab == 0 {
                HStack(spacing: 8) {
                    if !templates.isEmpty {
                        Menu(loaded?.name ?? "Load saved persona…") {
                            ForEach(templates) { t in
                                Button(t.name) {
                                    loaded = t
                                    p.name = t.name
                                    p.systemPrompt = t.systemPrompt ?? ""
                                    p.temperature = t.temperature ?? 1
                                    p.maxTokens = t.maxTokens ?? 0
                                }
                            }
                        }
                        .font(.ody(11)).fixedSize()
                    }
                    if loaded != nil { OdyButton("Delete") { confirmDelete = true } }
                    Spacer()
                    OdyButton(expanding ? "Expanding..." : "Expand") { expand() }
                        .disabled(expanding || (p.name.isEmpty && p.systemPrompt.isEmpty))
                        .help("AI expand — turn your notes into a full system prompt")
                }
                OdyField("Character name", text: $p.name)
                OdyTextArea("System prompt", text: $p.systemPrompt, minHeight: 120)
                    .opacity(expanding ? 0.3 : 1)
                    .overlay { if expanding { ProgressView("Expanding").font(.ody(11)) } }
            } else {
                SectionHeader("Prefix (before each message)")
                OdyTextArea("e.g. Answer in French:", text: $p.injectPrefix, minHeight: 50)
                SectionHeader("Suffix (after each message)")
                OdyTextArea("e.g. Be brief.", text: $p.injectSuffix, minHeight: 50)
            }
            HStack {
                Text("Temperature \(p.temperature, format: .number.precision(.fractionLength(1)))").font(.ody(11)).frame(width: 130, alignment: .leading)
                Slider(value: $p.temperature, in: 0...2, step: 0.1)
            }
            HStack {
                Text("Max tokens").font(.ody(11)).frame(width: 130, alignment: .leading)
                TextField("0 = no limit", value: $p.maxTokens, format: .number).textFieldStyle(.roundedBorder).frame(width: 100)
                Text(p.maxTokens == 0 ? "No limit" : "").font(.ody(10)).foregroundStyle(theme.palette.muted)
            }
            HStack {
                if model.preset?.isActive == true {
                    OdyButton("Turn off") {
                        var off = p
                        off.enabled = false
                        Task { await model.savePreset(off); dismiss() }
                    }
                }
                Spacer()
                OdyButton("Cancel") { dismiss() }
                OdyButton(tab == 0 ? "Start Persona" : "Start Prompt", prominent: true) {
                    var on = p
                    on.enabled = true
                    on.temperature = min(2, max(0, on.temperature))
                    if tab == 1, model.preset?.isActive != true { on.name = ""; on.systemPrompt = "" }
                    let template = templates.first { $0.name == on.name }
                    Task {
                        await model.savePreset(on)
                        // A named persona is also kept as a saved template (presets.js:746-896).
                        if !on.name.isEmpty {
                            try? await model.client.savePresetTemplate(
                                id: template?.id ?? "", name: on.name, systemPrompt: on.systemPrompt,
                                temperature: on.temperature, maxTokens: on.maxTokens)
                        }
                        dismiss()
                    }
                }
            }
        }
        .padding(20).frame(width: 480)
        .confirmationDialog("Delete \"\(loaded?.name ?? "")\"?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { deleteLoaded() }
        }
        .task {
            p = model.preset ?? CustomPreset()
            if p.name.isEmpty, let c = p.characterName { p.name = c }
            templates = (try? await model.client.presetTemplates()) ?? []
        }
    }

    /// POST /api/presets/expand with the current model (presets.js:103-158).
    private func expand() {
        expanding = true
        Task {
            defer { expanding = false }
            do {
                p.systemPrompt = try await model.client.expandPreset(name: p.name, prompt: p.systemPrompt,
                                                                    model: model.model?.name ?? "")
            } catch { model.notify(AppModel.describe(error)) }
        }
    }

    /// Deletes the loaded template; if it's the active persona, that turns off too (presets.js:236-266).
    private func deleteLoaded() {
        guard let t = loaded else { return }
        Task {
            do {
                try await model.client.deletePresetTemplate(id: t.id)
                templates.removeAll { $0.id == t.id }
                loaded = nil
                if model.preset?.isActive == true, model.preset?.name == t.name {
                    var off = model.preset ?? CustomPreset()
                    off.enabled = false
                    await model.savePreset(off)
                }
                p = CustomPreset()
            } catch { model.notify(AppModel.describe(error)) }
        }
    }
}
