import OdysseusKit
import SwiftUI

/// AI Defaults tab (static/index.html AI TAB, static/js/settings.js 141-728, 1345-1451,
/// 2966-3149): default/utility/vision/research/image models and the email writing style.
struct AIDefaultsPane: View {
    let store: SettingsStore
    @State private var catalog: [ModelEndpoint] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DefaultChatCard(store: store)
            UtilityModelCard(store: store)
            VisionCard(store: store, catalog: catalog)
            ResearchModelCard(store: store)
            ImageGenCard(store: store, catalog: catalog)
            WritingStyleCard(store: store)
        }
        // web: AI endpoints are refreshed when entering the AI panel.
        .task {
            await store.refreshEndpoints()
            catalog = (try? await store.client.models()) ?? []
        }
    }
}

// MARK: - Shared helpers

/// Shows "Saved" (cleared after 2s) or the save error, like the web's `-msg` spans.
@MainActor
func reportSave(_ error: String?, into status: Binding<Status>, ok: String = "Saved") async {
    if let error { status.wrappedValue = .error(error); return }
    let done = Status.ok(ok)
    status.wrappedValue = done
    try? await Task.sleep(for: .seconds(2))
    if status.wrappedValue == done { status.wrappedValue = Status() }
}

/// Endpoint menu entries, web `_endpointLabel`: "name (offline)".
@MainActor
func endpointOptions(_ store: SettingsStore, blank: String? = nil) -> [(value: String, label: String)] {
    (blank.map { [("", $0)] } ?? []) + store.enabledEndpoints.map { ($0.id, $0.name + ($0.online ? "" : " (offline)")) }
}

@MainActor
func modelOptions(_ store: SettingsStore, endpoint: String, blank: String? = nil,
                  filter: (String) -> Bool = { _ in true }) -> [(value: String, label: String)] {
    let models = sortedModels(store.endpoint(endpoint)?.models ?? []).filter(filter)
    return (blank.map { [("", $0)] } ?? []) + models.map { ($0, shortModel($0)) }
}

/// Header switch for a card (web: `.admin-switch` inside the h2).
struct CardToggle: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { EmptyView() }
            .toggleStyle(.ody)
            .fixedSize()
            .accessibilityLabel(label)
            .help(label)
    }
}

// MARK: - Default chat model

private struct DefaultChatCard: View {
    let store: SettingsStore
    @State private var endpoint = ""
    @State private var model = ""
    @State private var status = Status()

    var body: some View {
        SettingsCard("Default Chat Model", subtitle: "The model used when creating a new chat session.") {
            LabeledRow("Endpoint") {
                OdyMenu(selection: Binding(get: { endpoint }, set: { endpoint = $0; model = firstModel; save() }),
                        options: endpointOptions(store))
            }
            LabeledRow("Model") {
                OdyMenu(selection: Binding(get: { model }, set: { model = $0; save() }),
                        options: modelOptions(store, endpoint: endpoint))
            }
            StatusLine(status)
        }
        .onAppear {
            endpoint = store.string("default_endpoint_id")
            if store.endpoint(endpoint) == nil { endpoint = store.enabledEndpoints.first?.id ?? "" }
            model = store.string("default_model")
            if !(store.endpoint(endpoint)?.models.contains(model) ?? false) { model = firstModel }
        }
    }

    private var firstModel: String { modelOptions(store, endpoint: endpoint).first?.value ?? "" }

    private func save() {
        Task {
            let err = await store.save(["default_endpoint_id": .string(endpoint), "default_model": .string(model)])
            // The next new chat uses it; an open chat keeps its own model.
            if err == nil, store.model.selectedSessionID == nil { await store.model.applyDefaultChatModel() }
            await reportSave(err, into: $status)
        }
    }
}

// MARK: - Utility model

private struct UtilityModelCard: View {
    let store: SettingsStore
    @State private var endpoint = ""
    @State private var model = ""
    @State private var status = Status()

    var body: some View {
        SettingsCard("Utility Model (Recommended: Local Endpoint)",
                     subtitle: "Runs background tasks (compaction, cleanup, auto-naming, retrieving memories from files) on a small/local model instead of your chat model. Leave blank to use the chat model.") {
            LabeledRow("Endpoint") {
                OdyMenu(selection: Binding(get: { endpoint }, set: { endpoint = $0; model = ""; save() }),
                        options: endpointOptions(store, blank: "Same as chat"))
            }
            LabeledRow("Model") {
                OdyMenu(selection: Binding(get: { model }, set: { model = $0; save() }),
                        options: modelOptions(store, endpoint: endpoint, blank: "Same as chat"))
            }
            LabeledRow("Fallbacks") {
                ModelFallbackEditor(store: store, key: "utility_model_fallbacks",
                                    addHelp: "Add a model to try if the utility model fails")
            }
            StatusLine(status)
        }
        .onAppear {
            endpoint = store.endpoint(store.string("utility_endpoint_id")) != nil ? store.string("utility_endpoint_id") : ""
            model = store.string("utility_model")
        }
    }

    private func save() {
        Task {
            let err = await store.save(["utility_endpoint_id": .string(endpoint), "utility_model": .string(model)])
            await reportSave(err, into: $status)
        }
    }
}

/// Ordered `[{endpoint_id, model}]` list tried when the primary model fails
/// (web `_bindFallbackWidget`). Saves the whole list on every change.
struct ModelFallbackEditor: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let key: String
    var filter: (String) -> Bool = { _ in true }
    var addHelp = "Add a fallback model"

    private struct Row: Identifiable { let id = UUID(); var endpoint: String; var model: String }
    @State private var rows: [Row] = []
    @State private var status = Status()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                HStack(spacing: 6) {
                    Text("\(i + 1).").font(.ody(11)).foregroundStyle(theme.palette.muted).frame(width: 18, alignment: .leading)
                    OdyMenu(selection: Binding(get: { row.endpoint }, set: { ep in
                        rows[i].endpoint = ep
                        rows[i].model = modelOptions(store, endpoint: ep, filter: filter).first?.value ?? ""
                        save()
                    }), options: endpointOptions(store))
                    OdyMenu(selection: Binding(get: { row.model }, set: { rows[i].model = $0; save() }),
                            options: modelOptions(store, endpoint: row.endpoint, filter: filter))
                    OdyIconButton(symbol: "trash", label: "Remove fallback") {
                        rows.remove(at: i)
                        save()
                    }
                }
            }
            OdyButton("+ Add fallback") {
                let ep = store.enabledEndpoints.first?.id ?? ""
                rows.append(Row(endpoint: ep, model: modelOptions(store, endpoint: ep, filter: filter).first?.value ?? ""))
                save()
            }
            .help(addHelp)
            StatusLine(status)
        }
        .onAppear {
            rows = (store.settings[key]?.arrayValue ?? []).map {
                Row(endpoint: $0["endpoint_id"]?.stringValue ?? "", model: $0["model"]?.stringValue ?? "")
            }
        }
    }

    private func save() {
        let clean: [JSONValue] = rows.filter { !$0.endpoint.isEmpty && !$0.model.isEmpty }
            .map { .object(["endpoint_id": .string($0.endpoint), "model": .string($0.model)]) }
        Task {
            let err = await store.save([key: .array(clean)])
            if let err { status = .error(err) } else { status = Status() }
        }
    }
}

// MARK: - Vision

private let visionExclude = ["audio", "realtime", "tts", "dall-e", "embedding", "search", "whisper"]
private func isVisionModel(_ id: String) -> Bool { !visionExclude.contains { id.lowercased().contains($0) } }

private struct VisionCard: View {
    let store: SettingsStore
    let catalog: [ModelEndpoint]
    @State private var enabled = true
    @State private var model = ""
    @State private var status = Status()

    var body: some View {
        SettingsCard("Vision", subtitle: "Analyze images with a vision-capable model.", dimmed: !enabled, trailing: {
            CardToggle(label: "Analyze images with a vision-capable model",
                       isOn: Binding(get: { enabled }, set: { enabled = $0; save() }))
        }) {
            Group {
                LabeledRow("Model") {
                    OdyMenu(selection: Binding(get: { model }, set: { model = $0; save() }), options: options)
                }
                LabeledRow("Fallbacks") {
                    ModelFallbackEditor(store: store, key: "vision_model_fallbacks", filter: isVisionModel,
                                        addHelp: "Add a vision model to try if the one above fails")
                }
            }
            .disabled(!enabled)
            StatusLine(status)
        }
        .onAppear {
            enabled = store.bool("vision_enabled") != false
            model = store.string("vision_model")
        }
    }

    private var options: [(value: String, label: String)] {
        var ids = sortedModels(catalog.filter { $0.offline != true }.flatMap(\.models).filter(isVisionModel))
        if !model.isEmpty, !ids.contains(model) { ids.append(model) }
        return [("", "Auto-detect")] + ids.map { ($0, $0) }
    }

    private func save() {
        Task {
            let err = await store.save(["vision_enabled": .bool(enabled), "vision_model": .string(model)])
            await reportSave(err, into: $status)
        }
    }
}

// MARK: - Research model

private struct ResearchModelCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var endpoint = ""
    @State private var model = ""
    @State private var status = Status()

    var body: some View {
        SettingsCard("Research Model") {
            HStack(spacing: 4) {
                Text("Model used for Deep Research, more settings under").font(.ody(11)).foregroundStyle(theme.palette.muted)
                LinkButton("Search →") { store.tab = .search }
            }
            LabeledRow("Endpoint") {
                OdyMenu(selection: Binding(get: { endpoint }, set: { endpoint = $0; model = ""; save() }),
                        options: endpointOptions(store, blank: "Same as chat"))
            }
            LabeledRow("Model") {
                OdyMenu(selection: Binding(get: { model }, set: { model = $0; save() }),
                        options: modelOptions(store, endpoint: endpoint, blank: "Same as chat"))
            }
            StatusLine(status.text.isEmpty ? .info(summary) : status)
        }
        .onAppear {
            endpoint = store.endpoint(store.string("research_endpoint_id")) != nil ? store.string("research_endpoint_id") : ""
            model = store.string("research_model")
        }
    }

    /// web initResearchSettings → showStatus().
    private var summary: String {
        var parts: [String] = []
        if let ep = store.endpoint(endpoint) {
            parts.append("\(ep.name) / \(model.isEmpty ? "auto" : shortModel(model))")
        }
        if let t = store.int("research_max_tokens") { parts.append("Max tokens: \(t)") }
        if let t = store.int("research_extraction_timeout_seconds") { parts.append("Extract: \(t)s") }
        if let c = store.int("research_extraction_concurrency") { parts.append("Parallel: \(c)") }
        if let r = store.int("research_run_timeout_seconds") { parts.append(r == 0 ? "Max time: no limit" : "Max time: \(r)s") }
        return parts.isEmpty ? "Using chat defaults" : parts.joined(separator: " · ")
    }

    private func save() {
        Task {
            let err = await store.save(["research_endpoint_id": .string(endpoint), "research_model": .string(model)])
            await reportSave(err, into: $status)
        }
    }
}

// MARK: - Image generation

/// Image gen here is inpaint-only, so DALL-E / GPT-Image are excluded (settings.js 604-610).
private func isInpaintModel(_ id: String) -> Bool {
    let l = id.lowercased()
    return l.contains("inpaint") || l.contains("3.5-medium") || l.contains("3-5-medium") || l.contains("sd-3.5-med")
}

private struct ImageGenCard: View {
    let store: SettingsStore
    let catalog: [ModelEndpoint]
    @State private var enabled = false
    @State private var model = ""
    @State private var quality = "medium"
    @State private var status = Status()

    var body: some View {
        SettingsCard("Image Generation", subtitle: "Configure which model to use for image generation.", dimmed: !enabled, trailing: {
            CardToggle(label: "Image generation", isOn: Binding(get: { enabled }, set: { enabled = $0; save() }))
        }) {
            Group {
                LabeledRow("Model") {
                    OdyMenu(selection: Binding(get: { model }, set: { model = $0; save() }), options: options)
                }
                LabeledRow("Quality") {
                    OdyMenu(selection: Binding(get: { quality }, set: { quality = $0; save() }),
                            options: [("low", "Low (fastest, cheapest)"), ("medium", "Medium (default)"), ("high", "High (best quality)")])
                }
            }
            .disabled(!enabled)
            StatusLine(status)
        }
        .onAppear {
            enabled = store.bool("image_gen_enabled") == true
            model = store.string("image_model")
            if !store.string("image_quality").isEmpty { quality = store.string("image_quality") }
        }
    }

    private var options: [(value: String, label: String)] {
        let found = sortedModels(catalog.flatMap(\.models).filter(isInpaintModel))
        let missing = ["stable-diffusion-3.5-medium", "stable-diffusion-inpainting"].filter { !found.contains($0) }
        return [("", "Auto-detect")] + found.map { ($0, $0) } + missing.map { ($0, "\($0) (not detected)") }
    }

    private func save() {
        Task {
            let err = await store.save(["image_gen_enabled": .bool(enabled), "image_model": .string(model),
                                        "image_quality": .string(quality)])
            await reportSave(err, into: $status)
        }
    }
}

// MARK: - Writing style

private struct WritingStyleCard: View {
    let store: SettingsStore
    @State private var style = ""
    @State private var status = Status()
    @State private var extracting = false

    var body: some View {
        SettingsCard("Writing Style",
                     subtitle: "Used when AI drafts email replies. Keep this email-specific: greetings, sign-off, tone, and length.") {
            OdyTextArea("e.g. I write emails in this style. I don't use exclamation marks. I sign emails with: ...",
                        text: $style, minHeight: 110)
            HStack(spacing: 8) {
                if extracting { ProgressView().controlSize(.small) }
                StatusLine(status)
                Spacer()
                OdyButton("Extract from Sent (15 emails)", action: extract).disabled(extracting)
                OdyButton("Save", prominent: true, action: save)
            }
        }
        .task { style = (try? await store.client.emailWritingStyle()) ?? "" }
    }

    private func extract() {
        extracting = true
        status = .info("Analyzing your sent emails…")
        Task {
            do {
                style = try await store.client.extractEmailWritingStyle()
                status = .ok("✓ Style extracted")
            } catch {
                status = .error(AppModel.describe(error))
            }
            extracting = false
        }
    }

    private func save() {
        status = .info("Saving...")
        Task {
            do {
                try await store.client.setEmailWritingStyle(style)
                await reportSave(nil, into: $status, ok: "✓ Saved")
            } catch {
                status = .error(AppModel.describe(error))
            }
        }
    }
}
