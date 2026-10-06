import AppKit
import OdysseusKit
import SwiftUI

/// Settings → Add Models (index.html SERVICES TAB, admin.js initEndpointForm 801-1776):
/// a Local card (self-hosted URL, network scan, Ollama shortcut) and an API card
/// (provider picker, key, Proxy/API mode, GitHub Copilot / ChatGPT device sign-in).
struct AddModelsPane: View {
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LocalEndpointCard(store: store)
            APIEndpointCard(store: store)
        }
    }
}

/// The web's provider <select id="adm-epProvider">: value is the base URL or a device-flow key.
private struct Provider: Hashable {
    let label: String
    let value: String
    var device: DeviceFlowProvider?

    static let all: [Provider] = [
        .init(label: "Custom URL", value: ""),
        .init(label: "Anthropic", value: "https://api.anthropic.com"),
        .init(label: "DeepSeek", value: "https://api.deepseek.com/v1"),
        .init(label: "OpenAI", value: "https://api.openai.com/v1"),
        .init(label: "GitHub Copilot", value: "copilot", device: .copilot),
        .init(label: "ChatGPT Subscription", value: "chatgpt-subscription", device: .chatgptSubscription),
        .init(label: "OpenRouter", value: "https://openrouter.ai/api/v1"),
        .init(label: "Ollama Cloud", value: "https://ollama.com/api"),
        .init(label: "Groq", value: "https://api.groq.com/openai/v1"),
        .init(label: "Mistral", value: "https://api.mistral.ai/v1"),
        .init(label: "Together AI", value: "https://api.together.xyz/v1"),
        .init(label: "Fireworks AI", value: "https://api.fireworks.ai/inference/v1"),
        .init(label: "Google Gemini", value: "https://generativelanguage.googleapis.com/v1beta/openai"),
        .init(label: "xAI Grok", value: "https://api.x.ai/v1"),
        .init(label: "Z.AI (Zhipu)", value: "https://api.z.ai/api/paas/v4"),
        .init(label: "OpenCode Zen", value: "https://opencode.ai/zen/v1"),
        .init(label: "OpenCode Go", value: "https://opencode.ai/zen/go/v1"),
        .init(label: "Z.AI Coding Plan", value: "https://api.z.ai/api/coding/paas/v4"),
        .init(label: "NVIDIA", value: "https://integrate.api.nvidia.com/v1"),
    ]
}

/// "Added — found 3 models" style summary for add/test replies (admin.js _renderEndpointTestResult).
private func probeSummary(_ d: EndpointProbe, added: Bool) -> Status {
    let n = d.models?.count ?? 0
    let plural = n == 1 ? "" : "s"
    if d.status == "empty" { return .ok(added ? "Added — endpoint reachable, no models found" : "Online — no models found") }
    if d.online == true {
        if added { return .ok("Added — found \(n) model\(plural)") }
        let preview = (d.models ?? []).prefix(3).map(shortModel).joined(separator: ", ")
        return .ok("Online — found \(n) model\(plural)" + (preview.isEmpty ? "" : ": \(preview)\(n > 3 ? ", …" : "")"))
    }
    if added { return .error("Added (endpoint offline — will retry on next load)") }
    return .error(d.detail ?? d.pingError.map { "Offline — \($0)" } ?? "Offline")
}

// MARK: - Local card

private struct LocalEndpointCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var url = ""
    @State private var apiKey = ""
    @State private var showKey = false
    @State private var modelType = "llm"
    @State private var status = Status()
    @State private var busy: String?
    @State private var testTask: Task<Void, Never>?
    @State private var justAdded = false

    var body: some View {
        SettingsCard("Add Local Models (Endpoint)", subtitle: "Add a local model server (Ollama, llama.cpp, vLLM).") {
            OdyButton(busy == "test" ? "Testing..." : "Test", action: test).disabled(busy != nil)
            Menu {
                Button("Scan network", action: scan)
                Button("Add Ollama") { Task { url = await store.client.ollamaBaseURL(); status = .info("Ollama ready to test.") } }
                Button(showKey ? "Hide API key" : "API key") { showKey.toggle() }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More options").accessibilityLabel("More options")
        } content: {
            HStack(spacing: 6) {
                OdyMenu(selection: $modelType, options: [("llm", "LLM"), ("image", "Image")]).frame(width: 90)
                OdyField("Paste endpoint URL, e.g. http://localhost:11434/v1", text: $url).onSubmit(add)
                // Test doesn't block Add (admin.js only disables the test button while probing).
                OdyButton(busy == "add" ? "Adding..." : "Add", prominent: true, action: add).disabled(busy == "add" || busy == "scan")
            }
            if showKey { OdyField("API key (optional — for protected local endpoints)", text: $apiKey, secure: true) }
            if busy == "scan" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    StatusLine(text: "Scanning ports 8000-8020, 8080, 1234, 11434, and 11435 for model servers...")
                }
            }
            HStack(spacing: 8) {
                StatusLine(status)
                if justAdded { LinkButton("Added Models →") { store.tab = .addedModels } }
            }
        }
    }

    private func test() {
        let raw = url.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { status = .error("Enter a base URL to test"); return }
        busy = "test"; status = Status(); justAdded = false
        testTask = Task {
            defer { if busy == "test" { busy = nil }; testTask = nil }
            do {
                let d = try await store.client.testEndpoint(baseURL: EndpointURL.normalize(raw), apiKey: apiKey)
                if !Task.isCancelled { status = probeSummary(d, added: false) }
            } catch {
                if !Task.isCancelled { status = .error("Test failed: " + AppModel.describe(error)) }
            }
        }
    }

    private func add() {
        let raw = url.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { status = .error("Enter a base URL (e.g. http://localhost:8002/v1)"); return }
        testTask?.cancel()
        busy = "add"; status = Status(); justAdded = false
        Task {
            defer { busy = nil }
            do {
                let d = try await store.client.addEndpoint(NewEndpoint(
                    baseURL: EndpointURL.normalize(raw), apiKey: apiKey, endpointKind: "local",
                    modelRefreshMode: "auto", modelType: modelType))
                url = ""; apiKey = ""; modelType = "llm"
                status = d.status == "empty" ? .ok("Added — Ollama is running, no models pulled yet") : probeSummary(d, added: true)
                justAdded = true
                await store.endpointsChanged()
            } catch { status = .error(AppModel.describe(error)) }
        }
    }

    /// admin.js discover: scan, then auto-add each server as "Provider (host:port)".
    private func scan() {
        busy = "scan"; status = Status(); justAdded = false
        let names = ["llamacpp": "llama.cpp", "lmstudio": "LM Studio", "vllm": "vLLM", "ollama": "Ollama"]
        Task {
            defer { busy = nil }
            do {
                let items = try await store.client.discoverServers()
                guard !items.isEmpty else {
                    status = .error("No model servers found. Make sure vLLM, llama.cpp, SGLang, or Ollama is running. Docker users may need Ollama bound to a trusted reachable interface.")
                    return
                }
                var added = 0, skipped = 0
                for item in items {
                    var base = item.url.replacingOccurrences(of: "/chat/completions", with: "")
                    if base.hasSuffix("/") { base.removeLast() }
                    let host = base.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
                        .split(separator: "/").first.map(String.init) ?? base
                    let name = item.provider.flatMap { names[$0] }.map { "\($0) (\(host))" }
                    if let d = try? await store.client.addEndpoint(NewEndpoint(
                        baseURL: base, name: name, endpointKind: "local", modelRefreshMode: "auto")) {
                        if d.existing == true { skipped += 1 } else { added += 1 }
                    }
                }
                let total = items.reduce(0) { $0 + ($1.models?.count ?? 0) }
                let servers = items.map { item in
                    item.provider.flatMap { names[$0] }
                        ?? item.url.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
                            .split(separator: "/").first.map(String.init) ?? item.url
                }
                var parts = ["Found \(items.count) server\(items.count == 1 ? "" : "s") (\(servers.joined(separator: ", "))) with \(total) model\(total == 1 ? "" : "s")"]
                if added > 0 { parts.append("added \(added) new") }
                if skipped > 0 { parts.append("\(skipped) already added") }
                status = .ok(parts.joined(separator: " — "))
                justAdded = added > 0
                await store.endpointsChanged()
            } catch { status = .error("Scan failed: " + AppModel.describe(error)) }
        }
    }
}

// MARK: - API card

private struct APIEndpointCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var provider = Provider.all[2] // DeepSeek, the web's default
    @State private var url = Provider.all[2].value
    @State private var apiKey = ""
    /// proxy = routed via server, api = direct.
    @State private var kind = "api"
    @State private var status = Status()
    @State private var justAdded = false
    @State private var busy: String?
    @State private var testTask: Task<Void, Never>?
    @State private var device: DeviceSignIn?
    @State private var signTask: Task<Void, Never>?

    struct DeviceSignIn: Equatable {
        var provider: DeviceFlowProvider
        var code: String?
        var authURL: URL?
        var pollID: String?
    }

    var body: some View {
        SettingsCard("Add API Models (Endpoint)",
                     subtitle: "Connect a cloud provider (OpenAI, Anthropic, DeepSeek, OpenRouter, etc.).") {
            if busy == "test" {
                OdyButton("Cancel") { testTask?.cancel() }
            }
            OdyButton(busy == "test" ? "Testing..." : "Test", action: test)
                .disabled(busy != nil || provider.device != nil)
            Menu {
                Section("Connection mode") {
                    Toggle("Proxy — routed via server", isOn: Binding(get: { kind == "proxy" }, set: { if $0 { kind = "proxy" } }))
                    Toggle("API (direct) — browser→provider", isOn: Binding(get: { kind == "api" }, set: { if $0 { kind = "api" } }))
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More options").accessibilityLabel("More options")
        } content: {
            HStack(spacing: 6) {
                OdyMenu(selection: Binding(get: { provider }, set: pick),
                        options: Provider.all.map { ($0, $0.label) }).frame(width: 190)
                OdyField(provider.device == .copilot ? "GitHub Copilot uses GitHub account sign-in"
                         : provider.device == .chatgptSubscription ? "ChatGPT Subscription uses OpenAI account sign-in"
                         : "Base URL or pick provider", text: Binding(get: { url }, set: editURL))
                    .disabled(provider.device != nil)
            }
            HStack(spacing: 6) {
                OdyField(provider.device != nil ? "No API key needed" : "API key, e.g. sk-proj-AbCdEf…", text: $apiKey, secure: true)
                    .disabled(provider.device != nil)
                    .onSubmit(add)
                OdyButton(busy == "add" ? (device == nil ? "Adding..." : "Waiting...") : "Add", prominent: true, action: add)
                    .disabled(busy == "add")
            }
            HStack(spacing: 8) {
                StatusLine(status)
                if justAdded { LinkButton("Added Models →") { store.tab = .addedModels } }
            }
            if let device { devicePanel(device) }
        }
        .onDisappear {
            testTask?.cancel()
            signTask?.cancel()
            if let d = device, let id = d.pollID { Task { await store.client.deviceFlowCancel(d.provider, pollID: id) } }
        }
    }

    private func devicePanel(_ d: DeviceSignIn) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(d.provider == .copilot ? "Waiting for GitHub authorization..." : "Waiting for ChatGPT authorization...")
                    .font(.ody(11)).foregroundStyle(p.muted)
            }
            if let code = d.code {
                HStack(spacing: 8) {
                    Text("Code").font(.ody(10)).foregroundStyle(p.muted)
                    Text(code).font(.ody(15, .semibold)).tracking(2).textSelection(.enabled)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(p.codeBg, in: .rect(cornerRadius: 6))
                    CopyButton(text: code, label: "Copy code")
                }
            }
            if let auth = d.authURL {
                OdyButton((d.provider == .copilot ? "Authorize on GitHub" : "Authorize with OpenAI") + " ↗", prominent: true) {
                    NSWorkspace.shared.open(auth)
                }
            }
        }
        .padding(10)
        .background(p.tint(4), in: .rect(cornerRadius: 8))
    }

    private func pick(_ p: Provider) {
        provider = p
        status = Status(); justAdded = false
        if p.device != nil { url = ""; apiKey = ""; kind = "api"; return }
        url = p.value
        kind = p.value.isEmpty ? "proxy" : "api"
    }

    /// Typing a different URL drops back to "Custom URL" (admin.js urlInput listener).
    private func editURL(_ s: String) {
        url = s
        if !provider.value.isEmpty, s.trimmingCharacters(in: .whitespaces) != provider.value {
            provider = Provider.all[0]
            kind = "api"
        }
    }

    private var resolvedURL: String? {
        let raw = (url.isEmpty ? provider.value : url).trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        return !provider.value.isEmpty && raw == provider.value ? raw : EndpointURL.normalize(raw)
    }

    private func validate() -> String? {
        guard let u = resolvedURL else { status = .error("Select a provider or enter a base URL"); return nil }
        if !provider.value.isEmpty && apiKey.isEmpty { status = .error("API key is required for cloud providers"); return nil }
        return u
    }

    private func test() {
        status = Status(); justAdded = false
        guard let u = validate() else { return }
        busy = "test"
        testTask = Task {
            defer { if busy == "test" { busy = nil }; testTask = nil }
            do {
                let d = try await store.client.testEndpoint(baseURL: u, apiKey: apiKey, endpointKind: kind, refreshTimeout: "30")
                status = probeSummary(d, added: false)
            } catch is CancellationError {
                status = .info("Test canceled")
            } catch let e as URLError where e.code == .cancelled {
                status = .info("Test canceled")
            } catch { status = .error("Test failed: " + AppModel.describe(error)) }
        }
    }

    private func add() {
        if let flow = provider.device { signIn(flow); return }
        testTask?.cancel()
        status = Status(); justAdded = false
        guard let u = validate() else { return }
        busy = "add"
        // Gemini has no fast model list; proxies refresh manually (admin.js _modelRefreshModeForApiEndpoint).
        let host = URL(string: u)?.host()?.lowercased()
        let refresh = kind == "proxy" ? "manual" : (host == "generativelanguage.googleapis.com" ? nil : "auto")
        let ep = NewEndpoint(baseURL: u, name: provider.value.isEmpty ? nil : provider.label, apiKey: apiKey,
                             endpointKind: kind, modelRefreshMode: refresh, modelRefreshTimeout: "30",
                             requireModels: provider.value.range(of: "openrouter\\.ai|ollama\\.com", options: .regularExpression) != nil)
        Task {
            defer { busy = nil }
            do {
                let d = try await store.client.addEndpoint(ep)
                url = ""; apiKey = ""; provider = Provider.all[0]; kind = "proxy"
                status = probeSummary(d, added: true)
                justAdded = true
                await store.endpointsChanged()
            } catch { status = .error(AppModel.describe(error)) }
        }
    }

    /// providerDeviceFlow.js runProviderDeviceFlow: start, show the code, poll until done.
    private func signIn(_ flow: DeviceFlowProvider) {
        busy = "add"; status = .info("Starting \(flow.label) sign-in..."); justAdded = false
        signTask = Task {
            defer { busy = nil; device = nil }
            do {
                let start = try await store.client.deviceFlowStart(flow)
                device = DeviceSignIn(provider: flow, code: start.userCode, authURL: start.authURL(for: flow), pollID: start.pollId)
                status = Status()
                let deadline = Date().addingTimeInterval(TimeInterval(start.expiresIn ?? 900))
                var step = max(start.interval ?? 5, 2)
                while Date() < deadline {
                    try await Task.sleep(for: .seconds(step))
                    let poll = try await store.client.deviceFlowPoll(flow, pollID: start.pollId)
                    switch poll.status {
                    case "authorized":
                        let n = poll.endpoint?.models?.count ?? 0
                        status = .ok("Connected - \(n) \(flow.label) model\(n == 1 ? "" : "s") available.")
                        justAdded = true
                        await store.endpointsChanged()
                        return
                    case "failed":
                        status = .error("Authorization failed (\(poll.error ?? "denied")).")
                        return
                    default:
                        if let i = poll.interval { step = max(i, 2) }
                    }
                }
                status = .error("Authorization expired.")
            } catch is CancellationError {
            } catch { status = .error(AppModel.describe(error)) }
        }
    }
}
