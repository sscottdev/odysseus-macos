import AppKit
import Foundation
import OdysseusKit
import UniformTypeIdentifiers

/// The composer's slash commands (static/js/slashCommands.js). Chat commands run
/// natively; panel commands switch the sidebar area; setup wizards, guided tours
/// and the hidden novelty commands stay web-only.
@MainActor
enum SlashCommands {
    struct Row: Identifiable, Equatable {
        var token: String
        var aliases: [String] = []
        var category: String
        var help: String
        var usage: String?
        var id: String { token }
    }

    /// Autocomplete rows, in the web's categories (slashAutocomplete.js `_flatten`).
    static let rows: [Row] = [
        Row(token: "/new", aliases: ["/create"], category: "Chats", help: "Create new chat", usage: "/new [name]"),
        Row(token: "/rename", aliases: ["/mv"], category: "Chats", help: "Rename current chat", usage: "/rename Name"),
        Row(token: "/fork", aliases: ["/cp"], category: "Chats", help: "Fork chat (keep first N msgs)", usage: "/fork [N]"),
        Row(token: "/truncate", category: "Chats", help: "Delete older messages, keep last N", usage: "/truncate N"),
        Row(token: "/delete", aliases: ["/del", "/rm"], category: "Chats", help: "Delete chat", usage: "/delete [id|name]"),
        Row(token: "/archive", aliases: ["/tar"], category: "Chats", help: "Archive chat"),
        Row(token: "/favorite", aliases: ["/star", "/important"], category: "Chats", help: "Mark as favorite"),
        Row(token: "/unfavorite", aliases: ["/unstar"], category: "Chats", help: "Unmark favorite"),
        Row(token: "/switch", aliases: ["/goto", "/cd"], category: "Chats", help: "Switch to chat by name/id", usage: "/switch query"),
        Row(token: "/sort", category: "Chats", help: "Auto-sort into folders"),
        Row(token: "/info", aliases: ["/stat"], category: "Chats", help: "Show chat details"),
        Row(token: "/clear", category: "Chats", help: "Clear chat display"),
        Row(token: "/export", aliases: ["/cat"], category: "Chats", help: "Download as markdown", usage: "/export [md|json|txt|html]"),
        Row(token: "/attach", category: "Chats", help: "Attach a file by path", usage: "/attach <path>"),
        Row(token: "/web", category: "Quick toggles", help: "Toggle web search", usage: "/web [on|off]"),
        Row(token: "/bash", category: "Quick toggles", help: "Toggle bash/shell", usage: "/bash [on|off]"),
        Row(token: "/plan", category: "Quick toggles", help: "Toggle plan mode"),
        Row(token: "/workspace", category: "Agent", help: "Set the folder the agent works in", usage: "/workspace [show|set <path>|clear|pick]"),
        Row(token: "/memory", category: "Memory", help: "List all memories", usage: "/memory [list|add text|search q]"),
        Row(token: "/note", category: "Memory", help: "Quick-save a note", usage: "/note text"),
        Row(token: "/todo", category: "Productivity", help: "Add a todo", usage: "/todo text"),
        Row(token: "/skills", category: "Memory", help: "List, search, or run skills", usage: "/skills [list|search q|use name req]"),
        Row(token: "/model", category: "Settings", help: "Show current chat model"),
        Row(token: "/models", category: "Settings", help: "List available models"),
        Row(token: "/find", category: "Utility", help: "Search all conversations", usage: "/find query"),
        Row(token: "/compact", category: "Utility", help: "Compact older chat messages"),
        Row(token: "/usage", aliases: ["/tokens"], category: "Utility", help: "Show usage for the current chat"),
        Row(token: "/sh", aliases: ["/exec"], category: "Utility", help: "Run a shell command", usage: "/sh command"),
        Row(token: "/mcp", category: "Tools", help: "Show MCP server status"),
        Row(token: "/ping", category: "Utility", help: "Check if model endpoints are alive"),
        Row(token: "/settings", category: "Settings", help: "Open the Settings panel"),
        Row(token: "/theme", category: "Settings", help: "Change color theme"),
        Row(token: "/notes", category: "Tools", help: "Open Notes"),
        Row(token: "/tasks", category: "Tools", help: "Open Tasks"),
        Row(token: "/brain", aliases: ["/memories"], category: "Tools", help: "Open Brain"),
        Row(token: "/library", aliases: ["/docs"], category: "Tools", help: "Open Library"),
        Row(token: "/gallery", aliases: ["/photos"], category: "Tools", help: "Open Gallery"),
        Row(token: "/research", category: "Tools", help: "Open Deep Research"),
        Row(token: "/compare", category: "Tools", help: "Open Compare"),
        Row(token: "/cookbook", category: "Tools", help: "Open Cookbook"),
        Row(token: "/email", aliases: ["/mail"], category: "Tools", help: "Open Email"),
        Row(token: "/help", aliases: ["/?"], category: "Utility", help: "This help"),
    ]

    static var skills: [Row] = []

    /// Ranked matches for the composer text (slashAutocomplete.js `_scoreMatch`), max 14.
    static func matches(_ query: String) -> [Row] {
        let q = query.lowercased()
        guard q.hasPrefix("/"), !q.contains(" "), !q.contains("\n") else { return [] }
        let scored: [(Row, Int)] = (rows + skills).map { r in
            let t = r.token.lowercased()
            let score: Int
            if t == q { score = 1000 }
            else if r.aliases.contains(q) { score = 900 }
            else if t.hasPrefix(q) { score = 500 + (50 - (t.count - q.count)) }
            else if r.aliases.contains(where: { $0.hasPrefix(q) }) { score = 400 }
            else if t.contains(q) { score = 100 }
            else if q.count > 1, r.help.lowercased().contains(q.dropFirst()) { score = 25 }
            else { score = 0 }
            return (r, score)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(14).map(\.0)
    }

    static func loadSkills(_ client: OdysseusClient) async {
        let list = (try? await client.skillsCatalog()) ?? []
        skills = list.map { Row(token: $0.token, category: $0.category ?? "Skills", help: $0.help ?? "Run skill", usage: $0.usage) }
    }

    // MARK: Dispatch

    /// Runs `text` as a command. False means "not a command": send it to the model.
    static func run(_ text: String, model m: AppModel) async -> Bool {
        var parts = text.dropFirst().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return false }
        var cmd = parts.removeFirst().lowercased()
        // `/chats sub …` and `/toggle sub …` groups flatten to their sub-commands.
        let toggleGroup = ["toggle", "t"].contains(cmd)
        if ["chats", "chat", "session", "sessions", "s", "toggle", "t"].contains(cmd), let sub = parts.first {
            cmd = sub.lowercased(); parts.removeFirst()
        }
        // `/toggle research|rag [on|off]` (slashCommands.js:922-940, 1221).
        if toggleGroup, ["research", "r"].contains(cmd) { cmd = "toggle-research" }
        if toggleGroup, cmd == "rag" { cmd = "toggle-rag" }
        let arg = parts.joined(separator: " ")
        let c = m.client

        func reply(_ s: String) async { await say(s, model: m, echo: text) }
        func panel(_ f: Feature) -> Bool { m.feature = f; return true }

        switch cmd {
        case "new", "create", "mkdir":
            m.newChat()
            do {
                let s = try await c.createSession(name: arg, endpointID: m.model?.endpoint.endpointId, model: m.model?.name,
                                                  endpointURL: m.model?.endpoint.url)
                await m.refreshSessions()
                await m.open(s.id)
            } catch { m.notify(AppModel.describe(error)) }
        case "rename", "mv":
            guard let sid = m.selectedSessionID, !arg.isEmpty else { await reply("Usage: `/rename Name`"); break }
            await m.rename(sid, to: arg)
            await reply("Renamed to **\(arg)**")
        case "fork", "cp":
            guard let sid = m.selectedSessionID else { break }
            do {
                let f = try await c.fork(sessionID: sid, keepCount: Int(arg) ?? m.messages.count + m.historyOffset)
                await m.refreshSessions(); await m.open(f.id); m.notify("Forked → \(f.name)")
            } catch { m.notify(AppModel.describe(error)) }
        case "truncate":
            guard let sid = m.selectedSessionID, let n = Int(arg) else { await reply("Usage: `/truncate N`"); break }
            try? await c.truncate(sessionID: sid, keepCount: n)
            await m.reloadHistory()
        case "delete", "del", "rm":
            let target = arg.isEmpty ? m.selectedSessionID
                : m.sessions.first { $0.id == arg || $0.id.hasPrefix(arg) || $0.name == arg }?.id
            guard let target else { await reply("No chat matches `\(arg)`"); break }
            await m.delete(target)
            m.notify("Chat deleted")
        case "archive", "tar":
            guard let sid = m.selectedSessionID else { break }
            do { try await c.archiveSession(id: sid); m.newChat(); await m.refreshSessions(); m.notify("Chat archived") }
            catch { m.notify(AppModel.describe(error)) }
        case "favorite", "important", "star", "pin", "unfavorite", "unimportant", "unstar", "unpin":
            guard let sid = m.selectedSessionID else { break }
            let on = !cmd.hasPrefix("un")
            try? await c.setImportant(id: sid, on)
            await m.refreshSessions()
            m.notify(on ? "Marked as favorite" : "Unmarked favorite")
        case "switch", "goto", "cd":
            let q = arg.lowercased()
            if let s = m.sessions.first(where: { $0.id.hasPrefix(arg) || ($0.name ?? "").lowercased().contains(q) }) {
                await m.open(s.id)
            } else { await reply("No chat matches `\(arg)`") }
        case "sort":
            let r = try? await c.autoSortSessions()
            await m.refreshSessions()
            await reply("Sorted chats: \(r?["updated"]?.intValue ?? 0) moved into \(r?["folders"]?.arrayValue?.count ?? 0) folders.")
        case "info", "stat":
            guard let s = m.selectedSession else { await reply("No chat open."); break }
            await reply("""
            **\(s.name ?? "Untitled")**
            - id: `\(s.id)`
            - model: \(s.model ?? "—")
            - folder: \(s.folder ?? "—")
            - messages: \(s.messageCount ?? m.messages.count)
            - created: \(s.createdAt ?? "—")
            """)
        case "clear":
            m.messages = []
        case "export", "cat":
            guard let sid = m.selectedSessionID else { break }
            let fmt = ["md", "json", "txt", "html"].contains(arg) ? arg : "md"
            do {
                let data = try await c.exportSession(id: sid, format: fmt)
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "\(m.selectedSession?.name ?? "chat").\(fmt)"
                if panel.runModal() == .OK, let url = panel.url { try data.write(to: url) }
            } catch { m.notify(AppModel.describe(error)) }
        case "attach":
            let url = URL(filePath: (arg as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { await reply("No file at `\(arg)`"); break }
            m.addFiles([url])
        case "web", "search", "w":
            m.webSearch = arg == "on" ? true : arg == "off" ? false : !m.webSearch
            m.notify("Web search \(m.webSearch ? "on" : "off")")
        case "bash", "shell", "b":
            m.allowBash = arg == "on" ? true : arg == "off" ? false : !m.allowBash
            m.notify("Shell access \(m.allowBash ? "on" : "off")")
        case "toggle-research":
            m.setResearch(arg == "on" ? true : arg == "off" ? false : !m.chat.research)
            m.notify("Deep research \(m.chat.research ? "on for the next message" : "off")")
        case "toggle-rag":
            m.chat.rag = arg == "on" ? true : arg == "off" ? false : !m.chat.rag
            m.notify("Document search (RAG) \(m.chat.rag ? "on" : "off")")
        case "plan":
            m.planMode.toggle()
            m.notify("Plan mode \(m.planMode ? "on" : "off")")
        case "workspace", "ws":
            let sub = parts.first?.lowercased() ?? "show"
            switch sub {
            case "clear": m.workspace = nil; m.notify("Workspace cleared")
            case "set": await m.setWorkspace(parts.dropFirst().joined(separator: " "))
            case "pick":
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                if panel.runModal() == .OK, let url = panel.url { await m.setWorkspace(url.path) }
            case "show": await reply(m.workspace.map { "Workspace: `\($0)`" } ?? "No workspace set. `/workspace set <path>` or `/workspace pick`.")
            default: await m.setWorkspace(arg)
            }
        case "memory", "m":
            let sub = parts.first?.lowercased() ?? "list"
            let rest = parts.dropFirst().joined(separator: " ")
            switch sub {
            case "add", "echo":
                do { try await c.addMemory(rest); await reply("Saved to memory.") } catch { m.notify(AppModel.describe(error)) }
            case "search", "grep":
                let hits = (try? await c.searchMemories(rest)) ?? []
                await reply(hits.isEmpty ? "No memories match." : hits.prefix(20).map { "- \($0["text"]?.stringValue ?? "")" }.joined(separator: "\n"))
            default:
                let all = (try? await c.memories()) ?? []
                await reply(all.isEmpty ? "No memories yet." : all.prefix(40).map {
                    "- [\($0.category ?? "fact")] `\($0.id.prefix(8))` — \($0.text)"
                }.joined(separator: "\n"))
            }
        case "note", "n", "todo", "td":
            guard !arg.isEmpty else { await reply("Usage: `/\(cmd) text`"); break }
            do { try await c.addNote(arg, label: cmd.hasPrefix("t") ? "todo" : nil); m.notify("Saved: \(arg)") }
            catch { m.notify(AppModel.describe(error)) }
        case "skills", "skill":
            let sub = parts.first?.lowercased() ?? "list"
            if sub == "use" || sub == "run", parts.count >= 2 {
                return await runSkill(parts[1], request: parts.dropFirst(2).joined(separator: " "), model: m)
            }
            await loadSkills(c)
            await reply(skills.isEmpty ? "No skills yet." : skills.map { "- `\($0.token)` — \($0.help)" }.joined(separator: "\n"))
        case "model":
            await reply("Model: **\(m.model?.name ?? "none")** on \(m.model?.endpoint.endpointName ?? m.model?.endpoint.url ?? "—")")
        case "models":
            await m.refreshModels(force: false)
            await reply(m.endpoints.map { ep in
                "**\(ep.endpointName ?? ep.url)**\n" + (ep.models + (ep.modelsExtra ?? [])).map { "- \($0)" }.joined(separator: "\n")
            }.joined(separator: "\n\n"))
        case "find", "search-history":
            let hits = (try? await c.searchChats(arg)) ?? []
            await reply(hits.isEmpty ? "No matches." : hits.prefix(20).map {
                "- **\($0["session_name"]?.stringValue ?? $0["session_id"]?.stringValue ?? "chat")**: \(($0["content"]?.stringValue ?? $0["snippet"]?.stringValue ?? "").prefix(120))"
            }.joined(separator: "\n"))
        case "compact":
            await m.compact()
        case "usage", "cost", "tokens":
            let turns = m.messages.compactMap(\.metrics)
            let input = turns.compactMap(\.inputTokens).reduce(0, +), output = turns.compactMap(\.outputTokens).reduce(0, +)
            let ctx = m.context.map { "\nContext: \($0.usedTokens ?? 0)/\($0.contextLength ?? 0) tokens (\(Int($0.contextPercent ?? 0))%)" } ?? ""
            await reply("Input: \(input) tokens\nOutput: \(output) tokens\nReplies: \(turns.count)\(ctx)")
        case "sh", "exec", "run":
            do {
                let r = try await c.shell(arg)
                let out = [r.stdout, r.stderr].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                await reply("```\n\(out.isEmpty ? "(no output)" : out)\n```" + ((r.exitCode ?? 0) != 0 ? "\nExit code: \(r.exitCode!)" : ""))
            } catch { await reply("Shell failed: \(AppModel.describe(error))") }
        case "mcp":
            let r = try? await c.slashInfo("api/mcp/servers")
            let servers = r?["servers"]?.arrayValue ?? r?.arrayValue ?? []
            await reply(servers.isEmpty ? "No MCP servers." : servers.map {
                "- \($0["name"]?.stringValue ?? "server") - \($0["status"]?.stringValue ?? "?")"
            }.joined(separator: "\n"))
        case "ping":
            let r = try? await c.slashInfo("api/ping")
            await reply((r?["endpoints"]?.arrayValue ?? []).map {
                "- \($0["name"]?.stringValue ?? "?"): \($0["status"]?.stringValue ?? "?") \($0["latency_ms"]?.intValue.map { "(\($0) ms)" } ?? "")"
            }.joined(separator: "\n"))
        case "settings", "cfg", "config", "preferences": return panel(.settings)
        case "theme": return panel(.theme)
        case "notes": return panel(.notes)
        case "tasks": return panel(.tasks)
        case "brain", "memories": return panel(.brain)
        case "library", "docs", "documents": return panel(.library)
        case "gallery", "photos": return panel(.gallery)
        case "research": return panel(.research)
        case "compare": return panel(.compare)
        case "cookbook", "cook": return panel(.cookbook)
        case "email", "mail", "inbox": return panel(.email)
        case "open", "show":
            guard let f = Feature.allCases.first(where: { $0.rawValue == arg.lowercased() || $0.title.lowercased() == arg.lowercased() })
            else { await reply("Unknown panel `\(arg)`"); break }
            return panel(f)
        case "help", "?", "man", "commands":
            let grouped = Dictionary(grouping: rows, by: \.category)
            await reply(grouped.keys.sorted().map { cat in
                "**\(cat)**\n" + grouped[cat]!.map { "- `\($0.usage ?? $0.token)` — \($0.help)" }.joined(separator: "\n")
            }.joined(separator: "\n\n"))
        default:
            if skills.isEmpty { await loadSkills(c) }
            if skills.contains(where: { $0.token == "/" + cmd }) {
                return await runSkill(cmd, request: arg, model: m)
            }
            if let near = rows.first(where: { Self.distance($0.token.dropFirst().lowercased(), cmd) <= 2 }) {
                await reply("Unknown command `/\(cmd)`. Did you mean `\(near.token)`?")
                return true
            }
            return false
        }
        return true
    }

    /// Skills turn the request into a prompt and send it (slashCommands.js:358-372).
    static func runSkill(_ name: String, request: String, model m: AppModel) async -> Bool {
        do {
            let prompt = try await m.client.invokeSkill(name, request: request)
            m.send(prompt)
        } catch { m.notify(AppModel.describe(error)) }
        return true
    }

    /// Echoes the command and posts an "Odysseus" reply, both saved as slash rows.
    static func say(_ text: String, model m: AppModel, echo: String) async {
        m.messages.append(ChatMessage(role: .user, text: echo))
        var r = ChatMessage(role: .assistant, text: text)
        r.characterName = "Odysseus"
        m.messages.append(r)
        if let sid = m.selectedSessionID {
            try? await m.client.addMessage(sessionID: sid, role: "user", content: echo)
            try? await m.client.addMessage(sessionID: sid, role: "assistant", content: text)
        }
    }

    static func distance(_ a: some StringProtocol, _ b: some StringProtocol) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in stride(from: 1, through: b.count, by: 1) {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
