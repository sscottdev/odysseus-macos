import OdysseusKit
import SwiftUI

/// Search tab (static/index.html SEARCH TAB, static/js/settings.js 980-1331, 1453-1501):
/// web search provider + fallbacks + test, and Deep Research runtime limits.
struct SearchSettingsPane: View {
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WebSearchCard(store: store)
            DeepResearchCard(store: store)
        }
    }
}

/// `set-searchProvider` options, in order.
private let searchProviders: [(value: String, label: String)] = [
    ("searxng", "SearXNG (self-hosted)"), ("duckduckgo", "DuckDuckGo (free, no key)"), ("brave", "Brave Search"),
    ("google_pse", "Google PSE"), ("tavily", "Tavily"), ("serper", "Serper.dev"), ("disabled", "Disabled"),
]
private let searchLabels = ["searxng": "SearXNG", "duckduckgo": "DuckDuckGo", "brave": "Brave Search",
                            "google_pse": "Google PSE", "tavily": "Tavily", "serper": "Serper", "disabled": "Disabled"]
private let searchKeyFields = ["brave": "brave_api_key", "google_pse": "google_pse_key",
                               "tavily": "tavily_api_key", "serper": "serper_api_key"]
private let searchKeyPlaceholders = ["brave": "Brave API key", "google_pse": "Google API key",
                                     "tavily": "Tavily API key", "serper": "Serper API key"]
private let searchHints = [
    "searxng": "Private, self-hosted instance. Leave URL empty to use the SEARXNG_INSTANCE env var.",
    "duckduckgo": "No API key needed, but rate-limited — heavy use can return empty results. Configure a fallback below.",
    "brave": "Get your API key from [brave.com/search/api](https://brave.com/search/api/)",
    "google_pse": "Requires a Google API key and a Programmable Search Engine ID (CX). Create one at [programmablesearchengine.google.com](https://programmablesearchengine.google.com/)",
    "tavily": "AI-optimized search. 1,000 free credits/month at [tavily.com](https://tavily.com/)",
    "serper": "Google results via API. 2,500 free queries at [serper.dev](https://serper.dev/)",
    "disabled": "Web search and deep research tools will be unavailable.",
]

/// A provider's saved key, falling back to the legacy shared `search_api_key`.
@MainActor
private func savedKey(_ store: SettingsStore, _ provider: String) -> String {
    guard let field = searchKeyFields[provider] else { return "" }
    let own = store.string(field).trimmingCharacters(in: .whitespaces)
    return own.isEmpty ? store.string("search_api_key").trimmingCharacters(in: .whitespaces) : own
}

private struct WebSearchCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var provider = "searxng"
    @State private var count = "5"
    @State private var custom = ""
    @State private var url = ""
    @State private var key = ""
    @State private var cx = ""
    @State private var loaded = false
    @State private var testing = false
    @State private var message = Status()

    var body: some View {
        SettingsCard("Web Search", subtitle: "Search API used for web search and deep research.") {
            LabeledRow("Provider") {
                HStack(spacing: 6) {
                    OdyMenu(selection: Binding(get: { provider }, set: { provider = $0; key = savedKey(store, $0); save() }),
                            options: searchProviders)
                    OdyButton(testing ? "Testing…" : "Test", action: test).disabled(testing)
                        .help("Run a test query against the configured provider")
                }
            }
            LabeledRow("Results per query", help: "How many web search results to fetch per query") {
                HStack(spacing: 6) {
                    OdyMenu(selection: Binding(get: { count }, set: { count = $0; if $0 != "custom" { save() } }),
                            options: ["3", "5", "10", "20"].map { ($0, $0) } + [("custom", "Custom")])
                        .frame(width: 110)
                    if count == "custom" {
                        OdyField("Enter custom value", text: $custom).frame(width: 140).onSubmit { save() }
                    }
                }
            }
            if provider == "searxng" {
                LabeledRow("URL") { OdyField("http://localhost:8080 (optional)", text: $url).onSubmit { save() } }
            }
            if searchKeyFields[provider] != nil {
                LabeledRow("API Key") {
                    OdyField(searchKeyPlaceholders[provider] ?? "API key", text: $key, secure: true).onSubmit { save() }
                }
            }
            if provider == "google_pse" {
                LabeledRow("CX ID") { OdyField("Google PSE engine ID", text: $cx).onSubmit { save() } }
            }
            LabeledRow("Fallbacks", help: "Providers tried in order when the primary fails or hits a rate limit") {
                SearchFallbackChain(store: store, primary: provider, message: $message)
            }
            if let hint = searchHints[provider], let text = try? AttributedString(markdown: hint) {
                Text(text).font(.ody(11)).foregroundStyle(theme.palette.muted).tint(theme.palette.accent)
            }
            StatusLine(message.text.isEmpty ? activeStatus : message)
        }
        .onAppear(perform: load)
        // Text fields persist on change (debounced), like the web's `change` listeners.
        .task(id: "\(url)|\(key)|\(cx)") {
            guard loaded, url != store.string("search_url") || cx != store.string("google_pse_cx")
                    || key != savedKey(store, provider) else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { save() }
        }
    }

    private func load() {
        provider = store.string("search_provider").isEmpty ? "searxng" : store.string("search_provider")
        let n = store.int("search_result_count") ?? 5
        if [3, 5, 10, 20].contains(n) { count = String(n) } else { count = "custom"; custom = String(max(1, min(100, n))) }
        url = store.string("search_url")
        cx = store.string("google_pse_cx")
        key = savedKey(store, provider)
        loaded = true
    }

    /// web refreshStatus(): "Active: Label (key set|no key|url) · N results".
    private var activeStatus: Status {
        let active = store.string("search_provider").isEmpty ? "searxng" : store.string("search_provider")
        var extra = ""
        let hasKey = !savedKey(store, active).isEmpty
        if searchKeyFields[active] != nil { extra = hasKey ? " (key set)" : " (no key)" }
        else if active == "searxng", !store.string("search_url").isEmpty { extra = " (\(store.string("search_url")))" }
        let text = "Active: \(searchLabels[active] ?? active)\(extra) · \(store.int("search_result_count") ?? 5) results"
        let bad = active == "disabled" || (searchKeyFields[active] != nil && !hasKey)
        return Status(text: text, tone: bad ? .error : .neutral)
    }

    private var resultCount: Int {
        if count == "custom" {
            guard let v = Int(custom.trimmingCharacters(in: .whitespaces)), (1...100).contains(v) else {
                return store.int("search_result_count") ?? 5
            }
            return v
        }
        return Int(count) ?? 5
    }

    @discardableResult
    private func save() -> Task<Void, Never> {
        var patch: AppSettings = [
            "search_provider": .string(provider), "search_result_count": .number(Double(resultCount)),
            "search_url": .string(url.trimmingCharacters(in: .whitespaces)),
            "google_pse_cx": .string(cx.trimmingCharacters(in: .whitespaces)),
        ]
        if let field = searchKeyFields[provider] { patch[field] = .string(key.trimmingCharacters(in: .whitespaces)) }
        return Task {
            let err = await store.save(patch)
            await reportSave(err, into: $message)
        }
    }

    private func test() {
        guard provider != "disabled" else { message = .error("Pick a provider first"); return }
        testing = true
        message = Status()
        Task {
            await save().value   // persist the on-screen values so the test uses them
            let clock = ContinuousClock()
            let start = clock.now
            do {
                let r = try await store.client.testSearch(provider: provider)
                let ms = Int((clock.now - start) / .milliseconds(1))
                if let e = r.error { message = .error("✗ \(e) (\(ms)ms)") }
                else if let hits = r.results, let top = hits.first {
                    let title = String((top.title ?? top.url ?? "").prefix(60))
                    message = .ok("✓ \(hits.count) result\(hits.count == 1 ? "" : "s") · \(ms)ms · top: \(title)")
                } else { message = .error("⚠ No results returned (\(ms)ms)") }
            } catch {
                message = .error("✗ Test failed: \(AppModel.describe(error))")
            }
            testing = false
        }
    }
}

/// Ordered provider IDs tried after the primary (`search_fallback_chain`).
private struct SearchFallbackChain: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let primary: String
    @Binding var message: Status

    var body: some View {
        let chain = store.settings["search_fallback_chain"]?.arrayValue?.compactMap(\.stringValue) ?? []
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(chain.enumerated()), id: \.offset) { i, p in
                HStack(spacing: 6) {
                    Text("\(i + 1).").font(.ody(11)).foregroundStyle(theme.palette.muted).frame(width: 18, alignment: .leading)
                    // This row's value + every provider not yet used (and not the primary or Disabled).
                    let taken = Set(chain.enumerated().filter { $0.offset != i }.map(\.element) + [primary, "disabled"])
                    OdyMenu(selection: Binding(get: { p }, set: { var next = chain; next[i] = $0; save(next) }),
                            options: searchProviders.filter { $0.value == p || !taken.contains($0.value) })
                    OdyIconButton(symbol: "trash", label: "Remove fallback") {
                        var next = chain
                        next.remove(at: i)
                        save(next)
                    }
                }
            }
            let available = searchProviders.filter { !Set(chain + [primary, "disabled"]).contains($0.value) }
            if let first = available.first {
                OdyButton("+ Add fallback") { save(chain + [first.value]) }
                    .help("Add a search provider to try if the primary fails")
            }
        }
    }

    private func save(_ chain: [String]) {
        Task {
            let err = await store.save(["search_fallback_chain": .array(chain.map(JSONValue.string))])
            await reportSave(err, into: $message)
        }
    }
}

// MARK: - Deep Research runtime

private struct DeepResearchCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var maxTokens = ""
    @State private var extractTimeout = ""
    @State private var parallel = ""
    @State private var runTimeout = ""
    @State private var loaded = false
    @State private var status = Status()

    private let researchSearch: [(value: String, label: String)] = [
        ("", "Same as web search"), ("searxng", "SearXNG"), ("duckduckgo", "DuckDuckGo"), ("tavily", "Tavily"),
        ("brave", "Brave"), ("google", "Google"), ("serper", "Serper"),
    ]

    var body: some View {
        SettingsCard("Deep Research") {
            HStack(spacing: 4) {
                Text("Deep Research runtime settings. Default Model is picked in").font(.ody(11)).foregroundStyle(theme.palette.muted)
                LinkButton("AI Defaults →") { store.tab = .ai }
            }
            LabeledRow("Search") {
                OdyMenu(selection: Binding(get: { store.string("research_search_provider") }, set: { v in
                    Task { await reportSave(await store.save(["research_search_provider": .string(v)]), into: $status) }
                }), options: researchSearch.map { opt in
                    // Mark providers whose API key is missing (web updateSearchOptions).
                    searchKeyFields[opt.value] != nil && savedKey(store, opt.value).isEmpty ? (opt.value, opt.label + " (no key)") : opt
                })
            }
            LabeledRow("Max Tokens") { OdyField("8192 (default)", text: $maxTokens).onSubmit { save() } }
            LabeledRow("Extract Timeout", help: "How long the researcher waits for a single URL to fetch and extract before giving up on it. Slow sites get skipped. Default 90 seconds.") {
                OdyField("90 sec", text: $extractTimeout).onSubmit { save() }
            }
            LabeledRow("Extract Parallel", help: "How many URLs the researcher fetches and extracts in parallel. Higher is faster but uses more memory/CPU. Default 3.") {
                OdyField("3", text: $parallel).onSubmit { save() }
            }
            LabeledRow("Timeout") { OdyField("1800 sec (0 = no limit)", text: $runTimeout).onSubmit { save() } }
            StatusLine(status)
        }
        .onAppear {
            maxTokens = store.int("research_max_tokens").map(String.init) ?? ""
            extractTimeout = store.int("research_extraction_timeout_seconds").map(String.init) ?? ""
            parallel = store.int("research_extraction_concurrency").map(String.init) ?? ""
            runTimeout = store.int("research_run_timeout_seconds").map(String.init) ?? ""
            loaded = true
        }
        .task(id: "\(maxTokens)|\(extractTimeout)|\(parallel)|\(runTimeout)") {
            guard loaded, !patch.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { save() }
        }
    }

    /// Only in-range values are sent (settings.js 1416-1428); unchanged ones are skipped.
    private var patch: AppSettings {
        var p: AppSettings = [:]
        func put(_ key: String, _ raw: String, _ ok: (Int) -> Bool) {
            if let v = Int(raw.trimmingCharacters(in: .whitespaces)), ok(v), v != store.int(key) { p[key] = .number(Double(v)) }
        }
        put("research_max_tokens", maxTokens) { $0 >= 1024 }
        put("research_extraction_timeout_seconds", extractTimeout) { (15...3600).contains($0) }
        put("research_extraction_concurrency", parallel) { (1...12).contains($0) }
        put("research_run_timeout_seconds", runTimeout) { $0 == 0 || (60...86400).contains($0) }
        return p
    }

    private func save() {
        let p = patch
        guard !p.isEmpty else { return }
        Task { await reportSave(await store.save(p), into: $status) }
    }
}
