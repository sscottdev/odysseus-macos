import OdysseusKit
import SwiftUI

/// Settings → Added Models (admin.js loadEndpoints 469-799, Probe/Clear offline 1402-1553):
/// endpoints split into Local and API, enable/disable/delete, and a per-endpoint
/// model checklist that hides (local) or pins (API) models for the chat picker.
struct AddedModelsPane: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var probing: String?
    @State private var status = Status()

    private func category(_ ep: EndpointConfig) -> String {
        ep.category ?? (EndpointURL.isLocal(ep.baseUrl) ? "local" : "api")
    }

    /// Enabled first, original order kept within each group.
    private func rows(_ cat: String) -> [EndpointConfig] {
        let list = store.endpoints.filter { category($0) == cat }
        return list.filter(\.isEnabled) + list.filter { !$0.isEnabled }
    }

    private var offline: [EndpointConfig] { store.endpoints.filter { !$0.online } }

    var body: some View {
        SettingsCard("Added Models (Endpoints)",
                     subtitle: "Endpoints you've connected. Probe re-tests them all; Clear offline removes the dead ones.") {
            OdyButton(probing ?? "Probe", action: probeAll).disabled(probing != nil)
                .help("Re-test every endpoint and refresh online status")
            if !offline.isEmpty {
                OdyButton("Clear offline (\(offline.count))", action: clearOffline)
                    .help("Remove all endpoints currently marked offline")
            }
        } content: {
            StatusLine(status)
            if store.endpoints.isEmpty {
                Text("None").font(.ody(11)).foregroundStyle(theme.palette.muted)
            }
            ForEach(["local", "api"], id: \.self) { cat in
                let list = rows(cat)
                if !list.isEmpty {
                    SectionHeader(cat == "local" ? "Local" : "API").padding(.top, 4)
                    ForEach(list) { ep in EndpointRow(store: store, ep: ep, isLocal: cat == "local") }
                }
            }
        }
        .task { await store.refreshEndpoints() }
    }

    /// Probe-local, then refresh every endpoint's model list four at a time.
    private func probeAll() {
        probing = "Probing"
        Task {
            defer { probing = nil }
            try? await store.client.probeLocalEndpoints()
            let ids = store.endpoints.map(\.id)
            guard !ids.isEmpty else { status = .info("No endpoints to probe"); return }
            var done = 0, failed = 0
            let client = store.client
            await withTaskGroup(of: Bool.self) { group in
                var queue = ids[...]
                func next() {
                    guard let id = queue.popFirst() else { return }
                    group.addTask {
                        guard let r = try? await client.endpointModels(id: id, refresh: true, timeout: 20) else { return false }
                        return !r.failed
                    }
                }
                for _ in 0..<min(4, ids.count) { next() }
                for await ok in group {
                    done += 1
                    if !ok { failed += 1 }
                    probing = "Probing \(done)/\(ids.count)"
                    next()
                }
            }
            await store.endpointsChanged()
            let ok = ids.count - failed
            status = failed > 0 ? .error("Probed \(ok)/\(ids.count) endpoints; \(failed) failed") : .ok("Probed \(ids.count) endpoints")
        }
    }

    private func clearOffline() {
        let ids = offline.map(\.id)
        guard confirm(ids.count == 1 ? "Remove 1 offline endpoint?" : "Remove \(ids.count) offline endpoints?",
                      button: "Remove", destructive: true) else { return }
        Task {
            for id in ids { try? await store.client.deleteEndpoint(id: id) }
            await store.endpointsChanged()
            status = .ok("Removed \(ids.count) offline endpoint\(ids.count == 1 ? "" : "s")")
        }
    }
}

private struct EndpointRow: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let ep: EndpointConfig
    let isLocal: Bool
    @State private var expanded = false

    private var visibleCount: Int { ep.pickerRequiresPinning == true ? (ep.pinnedModels?.count ?? 0) : ep.models.count }
    private var totalCount: Int { ep.modelCount ?? visibleCount + (ep.hiddenCount ?? 0) }
    private var hasModels: Bool { ep.online && totalCount > 0 }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: isLocal ? "desktopcomputer" : "cloud").font(.system(size: 11)).foregroundStyle(p.accent)
                Text(ep.name).font(.ody(12, .semibold))
                if ep.modelType == "image" { Badge("Image", accent: true) }
                if let kind = ep.endpointKind, kind != "auto" { Badge(kind) }
                if ep.status == "empty" { Badge("no models") }
                else if ep.online { Badge("\(visibleCount)/\(totalCount) models enabled") }
                else { Badge("offline", off: true) }
                if !ep.isEnabled { Badge("disabled", off: true) }
                Spacer(minLength: 6)
                OdyButton(ep.isEnabled ? "Disable" : "Enable") {
                    Task { try? await store.client.toggleEndpoint(id: ep.id); await store.endpointsChanged() }
                }
                OdyButton("Delete", action: delete)
                if hasModels {
                    OdyIconButton(symbol: expanded ? "chevron.up" : "chevron.down",
                                  label: expanded ? "Hide models" : "Manage models") {
                        withAnimation(Motion.fast) { expanded.toggle() }
                    }
                }
            }
            .contentShape(.rect)
            .onTapGesture { if hasModels { withAnimation(Motion.fast) { expanded.toggle() } } }
            HStack(spacing: 4) {
                Text(ep.baseUrl).font(.ody(10)).foregroundStyle(p.muted).textSelection(.enabled)
                if isLocal { CopyButton(text: ep.baseUrl, label: "Copy URL").scaleEffect(0.8) }
                if ep.hasKey == true {
                    Text(ep.apiKeyFingerprint.map { "(key \($0))" } ?? "(key set)").font(.ody(10)).foregroundStyle(p.muted)
                }
                if hasModels && !expanded {
                    Text("Click to manage models").font(.ody(10)).foregroundStyle(p.muted.opacity(0.7))
                }
            }
            if expanded { EndpointModelsPanel(store: store, ep: ep) }
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border.opacity(0.6)))
        .opacity(ep.isEnabled ? 1 : 0.6)
    }

    /// Online endpoints confirm and list the settings that will be reset; offline ones go at once.
    private func delete() {
        Task {
            if ep.online {
                let deps = (try? await store.client.endpointDependents(id: ep.id)) ?? []
                let detail = deps.isEmpty ? nil
                    : "The following settings use this endpoint and will be reset:\n— " + deps.joined(separator: "\n— ")
                guard confirm("Delete this endpoint?", detail: detail, button: "Delete", destructive: true) else { return }
            }
            try? await store.client.deleteEndpoint(id: ep.id)
            await store.endpointsChanged()
        }
    }
}

/// The expandable model checklist (admin.js renderModels / _saveEpModelState).
private struct EndpointModelsPanel: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let ep: EndpointConfig
    @State private var models: [EndpointModel] = []
    @State private var checked: Set<String> = []
    @State private var query = ""
    @State private var loading = true
    @State private var warning: String?

    private var pinnedMode: Bool { models.contains(where: \.pickerRequiresPinning) }
    private var filtered: [EndpointModel] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? models : models.filter { ($0.display + " " + $0.id).lowercased().contains(q) }
    }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SectionHeader("Models")
                Spacer()
                LinkButton("Refresh") { Task { await load(refresh: true) } }
                if !models.isEmpty {
                    LinkButton("All") { setVisible(true) }
                    LinkButton("None") { setVisible(false) }
                }
            }
            if let warning { StatusLine(text: warning, tone: .error) }
            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); StatusLine(text: "Loading models…") }
            } else if models.isEmpty {
                Text("No models").font(.ody(11)).foregroundStyle(p.muted)
            } else {
                if models.count >= 8 { OdyField("Search \(models.count) models...", text: $query) }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(filtered) { m in
                        Toggle(isOn: Binding(get: { checked.contains(m.id) }, set: { on in
                            if on { checked.insert(m.id) } else { checked.remove(m.id) }
                            save()
                        })) {
                            Text(m.display).font(.ody(11)).help(m.id)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
        .padding(8)
        .background(p.bg.opacity(0.6), in: .rect(cornerRadius: 6))
        .task { await load(refresh: false) }
    }

    private func load(refresh: Bool) async {
        loading = true
        defer { loading = false }
        do {
            let r = try await store.client.endpointModels(id: ep.id, refresh: refresh)
            models = r.models.sorted { $0.display.lowercased() < $1.display.lowercased() }
            checked = Set(models.filter { pinnedMode ? $0.isPinned : !$0.isHidden }.map(\.id))
            warning = refresh ? r.warning : nil
            if refresh { await store.endpointsChanged() }
        } catch {
            warning = refresh ? "Model refresh failed; kept cached models." : "Failed to load models"
        }
    }

    /// All/None act on the rows the search shows.
    private func setVisible(_ on: Bool) {
        for m in filtered { if on { checked.insert(m.id) } else { checked.remove(m.id) } }
        save()
    }

    private func save() {
        let all = models.map(\.id)
        let pinned = pinnedMode
        let on = all.filter(checked.contains)
        Task {
            if pinned {
                try? await store.client.setEndpointModels(id: ep.id, pinned: on)
            } else {
                try? await store.client.setEndpointModels(id: ep.id, hidden: all.filter { !checked.contains($0) })
            }
            await store.endpointsChanged()
        }
    }
}
