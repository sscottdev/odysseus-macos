import AppKit
import OdysseusKit
import SwiftUI

/// Cookbook → Serve (web cookbookServe.js): models cached on the selected server,
/// each opening a serve form; plus the serves this cookbook has running, with
/// live status and Stop.
struct CookbookServeView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @Binding var handoff: CookbookHandoff.Envelope?
    @State private var serve: CookbookServeModel?

    var body: some View {
        Group {
            if let serve { ServeScreen(serve: serve) } else { Color.clear }
        }
        .task {
            if serve == nil {
                let s = CookbookServeModel(client: model.client)
                serve = s
                await s.load()
                consumeHandoff()
            }
        }
        .onChange(of: handoff?.id) { consumeHandoff() }
    }

    private func consumeHandoff() {
        guard let serve, let env = handoff, env.request.opensServe else { return }
        handoff = nil
        Task { await serve.handle(env.request) }
    }
}

private struct ServeScreen: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var serve: CookbookServeModel
    @State private var search = ""
    @State private var sort = "name"
    @State private var tag = ""

    private var visible: [CachedModel] {
        let favs = serve.favorites
        let q = search.lowercased().trimmingCharacters(in: .whitespaces)
        var list = serve.models.filter { m in
            !(m.isAdapter == true && m.isDiffusion != true && m.isVideo != true)
                && (tag.isEmpty || m.tag == tag)
                && (q.isEmpty || m.repoId.lowercased().contains(q))
        }
        switch sort {
        case "size-desc": list.sort { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
        case "size-asc": list.sort { ($0.sizeBytes ?? 0) < ($1.sizeBytes ?? 0) }
        case "recent": list.sort { ($0.mtime ?? 0) > ($1.mtime ?? 0) }
        default: list.sort { $0.repoId.localizedCaseInsensitiveCompare($1.repoId) == .orderedAscending }
        }
        return list.filter { favs.contains($0.repoId) } + list.filter { !favs.contains($0.repoId) }
    }

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let notice = serve.notice { noticeBar(notice) }
                if !serve.tasks.isEmpty { servingSection }
                toolbar
                Loadable(state: serve.scan, retry: { Task { await serve.refreshModels() } }) { _ in
                    let list = visible
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if list.isEmpty {
                            EmptyState(symbol: "shippingbox", title: serve.models.isEmpty ? "No cached models found" : "No matching models",
                                       detail: serve.models.isEmpty ? "Download a model in Browse, or add a model directory for this server in Settings." : nil)
                                .frame(height: 220)
                        }
                        ForEach(list) { m in modelCard(m) }
                    }
                }
                .frame(minHeight: 240, alignment: .top)
            }
            .padding(20)
        }
        .background(p.bg)
        .task { await serve.poll() }
    }

    // MARK: Running serves

    private var servingSection: some View {
        OdyPanel {
            SectionHeader("Serving")
            ForEach(serve.tasks) { t in taskRow(t) }
        }
    }

    private func taskRow(_ t: ServeTask) -> some View {
        let p = theme.palette
        let row = serve.statuses[t.sessionId]
        let status = serve.liveStatus(t)
        let alive = CookbookServeModel.isAlive(status)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                statusPill(status)
                Text(t.name).font(.ody(12, .semibold)).lineLimit(1)
                Text([t.host.isEmpty ? "local" : t.host, t.port.isEmpty ? nil : ":\(t.port)"].compactMap { $0 }.joined())
                    .font(.ody(11)).foregroundStyle(p.muted)
                if let phase = row?.phase, !phase.isEmpty, phase != status { Text(phase).font(.ody(11)).foregroundStyle(p.muted) }
                if let tps = row?.tps { Text(String(format: "%.1f tok/s", tps)).font(.ody(11)).foregroundStyle(p.muted) }
                Spacer()
                if serve.stopping.contains(t.sessionId) {
                    ProgressView().controlSize(.small)
                } else if alive {
                    OdyButton("Edit") { Task { await serve.handle(.edit(sessionId: t.sessionId)) } }
                        .help("Edit & relaunch with changed settings")
                    OdyButton("Stop") { Task { await serve.stop(t) } }
                } else {
                    OdyButton("Edit") { Task { await serve.handle(.edit(sessionId: t.sessionId)) } }
                        .help("Edit & relaunch with changed settings")
                    OdyIconButton(symbol: "xmark", label: "Dismiss \(t.name)") { Task { await serve.remove(t) } }
                }
            }
            if let msg = row?.diagnosis?.message, !msg.isEmpty {
                Text(msg).font(.ody(11)).foregroundStyle(p.accent).fixedSize(horizontal: false, vertical: true)
            } else if !alive, let tail = row?.outputTail?.trimmingCharacters(in: .whitespacesAndNewlines), !tail.isEmpty {
                Text(tail.split(separator: "\n").suffix(3).joined(separator: "\n"))
                    .font(.ody(10)).foregroundStyle(p.muted).lineLimit(3)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.codeBg, in: .rect(cornerRadius: 6))
            }
        }
        .padding(.vertical, 2)
    }

    private func statusPill(_ status: String) -> some View {
        let p = theme.palette
        let color: Color = switch status {
        case "ready": p.fg
        case "error", "crashed": p.accent
        case "running", "loading", "starting", "queued", "warming": p.fg.opacity(0.7)
        default: p.muted
        }
        return Text(status.isEmpty ? "unknown" : status)
            .font(.ody(10, .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: .capsule)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        let p = theme.palette
        let counts = Dictionary(grouping: serve.models.filter { !($0.isAdapter == true && $0.isDiffusion != true) }, by: \.tag).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Serve").font(.odySans(15, .semibold)).foregroundStyle(p.accent)
                Text("\(serve.models.count) cached").font(.ody(11)).foregroundStyle(p.muted)
                if !serve.server.modelDirs.isEmpty {
                    Text(serve.server.modelDirs.joined(separator: " · ")).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer()
                pickerMenu(serve.server.label, serve.servers.map { ($0.key, $0.label) }) { serve.serverKey = $0 }
                    .help("Server to scan and serve on")
                pickerMenu(["name": "Name", "size-desc": "Size ↓", "size-asc": "Size ↑", "recent": "Recent"][sort] ?? "Name",
                           [("name", "Name"), ("size-desc", "Size ↓"), ("size-asc", "Size ↑"), ("recent", "Recent")]) { sort = $0 }
                OdyIconButton(symbol: "arrow.clockwise", label: "Refresh cached models on selected server") {
                    Task { await serve.refreshModels() }
                }
            }
            OdyField("Search cached models…", text: $search)
            if !counts.isEmpty {
                HStack(spacing: 6) {
                    chip("All (\(serve.models.count))", "")
                    ForEach(["llm", "image", "lora", "embedding", "tts", "stt", "other"].filter { counts[$0] != nil }, id: \.self) { t in
                        chip("\(t) (\(counts[t] ?? 0))", t)
                    }
                }
            }
        }
    }

    private func chip(_ title: String, _ value: String) -> some View {
        let p = theme.palette
        let on = tag == value
        return Button { tag = value } label: {
            Text(title).font(.ody(11))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(on ? p.accent : p.fg.opacity(0.75))
                .background(on ? p.accent.opacity(0.14) : p.tint(5), in: .capsule)
                .overlay(Capsule().stroke(on ? p.accent.opacity(0.5) : p.border.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }

    private func pickerMenu(_ title: String, _ options: [(String, String)], _ pick: @escaping (String) -> Void) -> some View {
        let p = theme.palette
        return Menu {
            ForEach(options, id: \.0) { value, label in Button(label) { pick(value) } }
        } label: {
            HStack(spacing: 4) {
                Text(title).font(.ody(11)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(p.muted)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(p.tint(5), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    // MARK: Model cards

    private func modelCard(_ m: CachedModel) -> some View {
        let p = theme.palette
        let open = serve.expanded == m.repoId
        let fav = serve.favorites.contains(m.repoId)
        let backend = ServeCommand.detectBackend(m, target: serve.target)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.fast) { serve.expanded = open ? nil : m.repoId }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(m.shortName).font(.ody(12, .semibold)).foregroundStyle(p.fg).lineLimit(1)
                                if fav { badge("pinned", p.accent) }
                                if serve.isServing(m.repoId) { badge("running", p.fg) }
                                if m.status == "downloading" { badge("downloading", p.muted) }
                            }
                            Text(meta(m)).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(ServeCommand.label(backend)).font(.ody(10)).foregroundStyle(p.muted)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Serve \(m.shortName)")
                OdyIconButton(symbol: fav ? "bookmark.fill" : "bookmark", label: fav ? "Unfavorite \(m.shortName)" : "Favorite \(m.shortName)",
                              tinted: fav) { Task { await serve.toggleFavorite(m.repoId) } }
                if m.repoId.contains("/") {
                    OdyIconButton(symbol: "arrow.up.right.square", label: "Open \(m.repoId) on Hugging Face") {
                        if let url = URL(string: "https://huggingface.co/\(m.repoId)") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            if open { ServeForm(model: serve, cached: m).id(m.repoId + serve.serverKey) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(open ? p.tint(6) : p.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(open ? p.accent.opacity(0.5) : p.border.opacity(0.7)))
    }

    private func meta(_ m: CachedModel) -> String {
        var parts: [String] = []
        if m.repoId.contains("/") { parts.append(String(m.repoId.split(separator: "/")[0])) }
        if let s = m.size ?? m.sizeBytes.map({ String(format: "%.1f GB", $0 / 1_073_741_824) }) { parts.append(s) }
        if let path = m.path { parts.append(path) }
        if m.runnableGGUFs.count > 1 { parts.append("\(m.runnableGGUFs.count) GGUFs") }
        return parts.joined(separator: " · ")
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.ody(9, .semibold)).foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.12), in: .capsule)
    }

    private func noticeBar(_ n: (text: String, error: Bool)) -> some View {
        let p = theme.palette
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: n.error ? "exclamationmark.triangle" : "checkmark.circle").font(.system(size: 12))
            Text(n.text).font(.ody(11)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer()
            OdyIconButton(symbol: "xmark", label: "Dismiss") { serve.notice = nil }
        }
        .foregroundStyle(n.error ? p.accent : p.fg)
        .padding(10)
        .background((n.error ? p.accent : p.fg).opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke((n.error ? p.accent : p.border).opacity(0.5)))
    }
}
