import OdysseusKit
import SwiftUI

/// Settings → Agent Tools (index.html TOOLS TAB): agent loop limits
/// (settings.js initAgentSettings 1504-1553) and built-in tool toggles
/// (admin.js loadBuiltinTools 1860-2064).
struct AgentToolsPane: View {
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AgentLimitsCard(store: store)
            BuiltinToolsCard(store: store)
        }
    }
}

private struct AgentLimitsCard: View {
    let store: SettingsStore
    @State private var tools = ""
    @State private var rounds = ""
    @State private var status = Status()

    var body: some View {
        SettingsCard("Agent", subtitle: "Controls for the agent tool loop.") {
            LabeledRow("Tool call limit") {
                OdyField("0 = unlimited", text: $tools).frame(maxWidth: 160).onSubmit(save)
            }
            LabeledRow("Max steps per message") {
                OdyField("20", text: $rounds).frame(maxWidth: 160).onSubmit(save)
            }
            HStack {
                StatusLine(status)
                Spacer()
                OdyButton("Save", action: save)
            }
        }
        .onAppear {
            if let t = store.int("agent_max_tool_calls"), t > 0 { tools = String(t) }
            if let r = store.int("agent_max_rounds") { rounds = String(r) }
            status = .info(summary(Int(tools) ?? 0, Int(rounds) ?? 20))
        }
    }

    private func summary(_ t: Int, _ r: Int) -> String {
        (t > 0 ? "Limit: \(t) tool calls" : "Unlimited tool calls") + " · \(r) steps/message"
    }

    /// clampInt: blank/non-numeric falls back to the default.
    private func clamp(_ raw: String, _ lo: Int, _ hi: Int, _ dflt: Int) -> Int {
        guard let n = Int(raw.trimmingCharacters(in: .whitespaces)) else { return dflt }
        return max(lo, min(n, hi))
    }

    private func save() {
        let t = clamp(tools, 0, 1000, 0)
        let r = clamp(rounds, 1, 200, 20)
        tools = String(t)
        rounds = String(r)
        Task {
            if let err = await store.save(["agent_max_tool_calls": .number(Double(t)), "agent_max_rounds": .number(Double(r))]) {
                status = .error(err)
            } else {
                status = .ok(summary(t, r))
            }
        }
    }
}

/// TOOL_META (admin.js 1861-1893).
private struct ToolMeta {
    let name, desc, cat, ctx: String
}

private let toolMeta: [String: ToolMeta] = [
    "bash": .init(name: "Shell", desc: "Execute bash commands", cat: "Code", ctx: "~200"),
    "python": .init(name: "Python", desc: "Run Python scripts", cat: "Code", ctx: "~200"),
    "read_file": .init(name: "Read File", desc: "Read files from disk", cat: "Code", ctx: "~150"),
    "write_file": .init(name: "Write File", desc: "Write/create files", cat: "Code", ctx: "~150"),
    "web_search": .init(name: "Web Search", desc: "Search the web via SearXNG", cat: "Search", ctx: "~300"),
    "search_chats": .init(name: "Search Chats", desc: "Search conversation history", cat: "Search", ctx: "~150"),
    "create_document": .init(name: "Create Document", desc: "Create new documents", cat: "Documents", ctx: "~200"),
    "update_document": .init(name: "Update Document", desc: "Modify existing documents", cat: "Documents", ctx: "~200"),
    "edit_document": .init(name: "Edit Document", desc: "Find & replace in documents", cat: "Documents", ctx: "~200"),
    "suggest_document": .init(name: "Suggest Changes", desc: "Propose document edits", cat: "Documents", ctx: "~200"),
    "manage_documents": .init(name: "Manage Documents", desc: "List, delete, organize docs", cat: "Documents", ctx: "~150"),
    "generate_image": .init(name: "Generate Image", desc: "Create images via AI", cat: "Media", ctx: "~150"),
    "manage_memory": .init(name: "Memory", desc: "Save and recall memories", cat: "Knowledge", ctx: "~200"),
    "manage_skills": .init(name: "Skills", desc: "Learn and use procedures", cat: "Knowledge", ctx: "~200"),
    "manage_rag": .init(name: "RAG / Docs", desc: "Query indexed documents", cat: "Knowledge", ctx: "~150"),
    "chat_with_model": .init(name: "Chat with Model", desc: "Talk to another AI model", cat: "Multi-Agent", ctx: "~200"),
    "pipeline": .init(name: "Pipeline", desc: "Multi-step AI workflows", cat: "Multi-Agent", ctx: "~200"),
    "ask_teacher": .init(name: "Ask Teacher", desc: "Query a more capable model", cat: "Multi-Agent", ctx: "~150"),
    "send_to_session": .init(name: "Send to Session", desc: "Send message to another chat", cat: "Sessions", ctx: "~100"),
    "create_session": .init(name: "Create Session", desc: "Start a new chat session", cat: "Sessions", ctx: "~100"),
    "list_sessions": .init(name: "List Sessions", desc: "Browse existing sessions", cat: "Sessions", ctx: "~100"),
    "manage_session": .init(name: "Manage Session", desc: "Rename, archive, configure", cat: "Sessions", ctx: "~100"),
    "list_models": .init(name: "List Models", desc: "Show available models", cat: "System", ctx: "~100"),
    "ui_control": .init(name: "UI Control", desc: "Change theme, layout, settings", cat: "System", ctx: "~150"),
    "manage_tasks": .init(name: "Tasks", desc: "Schedule automated tasks", cat: "System", ctx: "~150"),
    "api_call": .init(name: "API Call", desc: "Make HTTP requests", cat: "System", ctx: "~200"),
    "manage_endpoints": .init(name: "Endpoints", desc: "Add/remove model endpoints", cat: "System", ctx: "~100"),
    "manage_mcp": .init(name: "MCP Servers", desc: "Manage MCP connections", cat: "System", ctx: "~100"),
    "manage_webhooks": .init(name: "Webhooks", desc: "Configure webhook events", cat: "System", ctx: "~100"),
    "manage_tokens": .init(name: "API Tokens", desc: "Manage API access tokens", cat: "System", ctx: "~100"),
    "manage_settings": .init(name: "Settings", desc: "Change app settings", cat: "System", ctx: "~100"),
]

private let categoryOrder = ["Code", "Search", "Documents", "Media", "Knowledge", "Multi-Agent", "Sessions", "System", "Other"]

private struct BuiltinToolsCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var state: LoadState<[BuiltinTool]> = .loading
    @State private var open: Set<String> = []
    @State private var status = Status()

    var body: some View {
        SettingsCard("Built-in Tools", subtitle: "Enable or disable tools available to the AI agent.") {
            Loadable(state: state, retry: { Task { await load() } }) { tools in
                if tools.isEmpty {
                    Text("No tools found").font(.ody(11)).foregroundStyle(theme.palette.muted)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(categoryOrder, id: \.self) { cat in
                            let items = tools.filter { meta($0.id).cat == cat }
                            if !items.isEmpty { category(cat, items) }
                        }
                    }
                }
            }
            .frame(minHeight: 40)
            StatusLine(status)
        }
        .task { await load() }
    }

    private func meta(_ id: String) -> ToolMeta {
        toolMeta[id] ?? ToolMeta(name: id, desc: "", cat: "Other", ctx: "?")
    }

    private func category(_ cat: String, _ items: [BuiltinTool]) -> some View {
        let p = theme.palette
        let enabled = items.filter(\.enabled).count
        let isOpen = open.contains(cat)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.fast) { if isOpen { open.remove(cat) } else { open.insert(cat) } }
                } label: {
                    HStack {
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(isOpen ? 0 : -90)).foregroundStyle(p.muted)
                        Text(cat).font(.ody(12, .semibold))
                        Spacer()
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isOpen ? "Collapse \(cat)" : "Expand \(cat)")
                Text("\(enabled)/\(items.count)").font(.ody(10)).foregroundStyle(p.muted)
                Toggle("", isOn: Binding(get: { enabled == items.count },
                                         set: { on in save(items.map { ($0.id, on) }) }))
                    .toggleStyle(.ody).labelsHidden().fixedSize()
                    .accessibilityLabel("Enable all \(cat) tools")
            }
            .padding(.vertical, 5)
            if isOpen {
                ForEach(items) { tool in
                    let m = meta(tool.id)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).font(.ody(12))
                            if !m.desc.isEmpty { Text(m.desc).font(.ody(10)).foregroundStyle(p.muted) }
                        }
                        Spacer()
                        Text(m.ctx).font(.ody(10)).foregroundStyle(p.muted).help("Approximate context tokens used")
                        Toggle("", isOn: Binding(get: { tool.enabled }, set: { on in save([(tool.id, on)]) }))
                            .toggleStyle(.ody).labelsHidden().fixedSize()
                            .accessibilityLabel(m.name)
                    }
                    .padding(.leading, 18).padding(.vertical, 3)
                }
            }
            Rectangle().fill(p.border.opacity(0.5)).frame(height: 1)
        }
    }

    private func load() async {
        do { state = .loaded(try await store.client.builtinTools()) } catch { state = .failed(AppModel.describe(error)) }
    }

    /// _saveToolState: merge the change onto fresh server state, then post the whole disabled list.
    private func save(_ changes: [(String, Bool)]) {
        Task {
            do {
                var latest = try await store.client.builtinTools()
                for (id, on) in changes {
                    if let i = latest.firstIndex(where: { $0.id == id }) { latest[i].enabled = on }
                }
                try await store.client.setDisabledTools(latest.filter { !$0.enabled }.map(\.id))
                state = .loaded(latest)
                status = Status()
            } catch {
                status = .error(AppModel.describe(error))
                await load()
            }
        }
    }
}
