import AppKit
import Foundation
import Observation
import OdysseusKit

/// State behind the Cookbook's Scan / Download browser (web: cookbook-hwfit.js).
/// One shared instance so switching Cookbook tabs keeps the last scan, like the
/// web's in-page cache. Filters the web keeps in localStorage live in UserDefaults.
@MainActor @Observable
final class CookbookBrowseStore {
    static let shared = CookbookBrowseStore()

    enum Phase: Equatable { case idle, loading(fresh: Bool), failed(String), loaded }

    // MARK: Servers
    private(set) var servers: [CookbookServer] = []
    var serverKey = "local" {
        didSet { if serverKey != oldValue { serverChanged() } }
    }
    var server: CookbookServer? { servers.first { $0.key == serverKey } }
    var target: HWTarget { HWTarget(server) }
    var windowsTarget: Bool { (server?.platform ?? system?.platform ?? "").lowercased().hasPrefix("win") }

    // MARK: Filters
    var useCase = HWFitQuery.UseCase.general
    var search = ""
    var engine = "" { didSet { refreshVisible() } }
    var quant = ""
    var contextIndex = CookbookBrowseStore.savedContextIndex() {
        didSet {
            let ctx = HWFit.contextPresets[contextIndex]
            UserDefaults.standard.set(ctx, forKey: "hwfit_target_context_v1")
            // A target context ranks best by smallest footprint; Max goes back to score.
            if ctx > 0 { setSort(.vram, ascending: true) } else { setSort(.score, ascending: false) }
        }
    }
    var fitOnly = UserDefaults.standard.bool(forKey: "hwfit_fit_only_v1") {
        didSet {
            UserDefaults.standard.set(fitOnly, forKey: "hwfit_fit_only_v1")
            if !fitOnly { setSort(.vram, ascending: true) }
        }
    }
    private(set) var sort = HWFit.Sort.newest
    private(set) var ascending = false
    var manual: HWFitQuery.Manual? = CookbookBrowseStore.savedManual() {
        didSet {
            UserDefaults.standard.set(manual.flatMap { try? JSONEncoder().encode($0) }, forKey: "hwfit_manual_hardware_v1")
        }
    }
    /// GPU budget: nil = no override; `gpuChoiceSet` false = not picked yet (defaults after the first scan).
    private(set) var gpuChoice: Int?
    private(set) var gpuChoiceSet = false
    private(set) var gpuGroup = 0
    private(set) var dismissed: Set<String> = []
    private(set) var removed: Set<String> = []

    // MARK: Results
    private(set) var phase = Phase.idle
    private(set) var busy = false
    private(set) var system: HWSystem?
    /// Hardware from the first scan, which the GPU toggles are built from.
    private(set) var toggleSystem: HWSystem?
    private(set) var rows: [FitModel] = []
    private(set) var visible: [FitModel] = []
    private(set) var cachedIDs: Set<String> = []
    /// The cached-model scan for this server has answered (web `_cachedModelIds` non-null).
    private(set) var cachedKnown = false
    private var cachedShortNames: Set<String> = []
    private(set) var liveGPUs: [CookbookGPUs.GPU] = []
    var selectedID: String?

    // Trending
    var trendingOpen = false
    private(set) var trending: LoadState<[HFLatestModel]>?
    private var trendingFor: String?

    @ObservationIgnored private var ollamaLib: [OllamaLibraryModel]?
    @ObservationIgnored private var loadedKey: LoadKey?
    @ObservationIgnored private var freshPending = false
    @ObservationIgnored private var catalogRefreshed = false
    @ObservationIgnored private var cachedFor: String?
    @ObservationIgnored private var stateLoaded = false

    struct LoadKey: Hashable { var query: HWFitQuery; var nonce: Int }
    private(set) var nonce = 0

    /// Everything that changes the server's answer; `.task(id:)` reloads on change.
    var loadKey: LoadKey {
        var q = HWFitQuery()
        q.target = target
        q.useCase = useCase
        q.search = search.trimmingCharacters(in: .whitespaces)
        q.quant = quant
        q.context = HWFit.contextPresets[contextIndex]
        q.ignoreGPU = dismissed.contains("gpu") || dismissed.contains("vram")
        q.ignoreRAM = dismissed.contains("ram")
        q.manual = manual
        q.fitOnly = fitOnly
        if !q.hasOverrides {  // the server ignores pool overrides then
            q.gpuCount = gpuChoice
            q.gpuGroup = gpuGroup
        }
        return LoadKey(query: q, nonce: nonce)
    }

    // MARK: Loading

    func loadServers(_ client: OdysseusClient) async {
        guard !stateLoaded, let state = try? await client.cookbookState() else { return }
        stateLoaded = true
        var list = (state.env?.servers ?? []).filter { !$0.isLocal }
        list.insert(state.env?.servers?.first(where: \.isLocal) ?? CookbookServer(name: "Local"), at: 0)
        servers = list
        // Land on the user's default server, like the web on open.
        if let def = state.env?.defaultServer, !def.isEmpty, def != "local",
           let s = list.first(where: { $0.host == def || $0.key == def }) {
            serverKey = s.key
        }
    }

    func load(_ client: OdysseusClient, key: LoadKey) async {
        let fresh = freshPending
        guard key != loadedKey || fresh else { return }
        // Debounce typing (web: 400ms); cancelled by the next keystroke.
        if let last = loadedKey, last.query.search != key.query.search {
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
        }
        freshPending = false
        var q = key.query
        q.fresh = fresh
        q.refreshCatalog = !catalogRefreshed
        if rows.isEmpty || fresh { phase = .loading(fresh: fresh) }
        busy = true
        defer { busy = false }
        var droppedQuant = false
        let target = q.target
        Task { await loadServerSide(client, target: target) }
        do {
            var r = try await client.hwfitModels(q)
            if Task.isCancelled { return }
            if q.useCase != .imageGen, !q.quant.isEmpty, r.error == nil, r.models.isEmpty {
                // Nothing in that quant: show every quant instead (web fallback).
                var all = q
                all.quant = ""
                let fb = try await client.hwfitModels(all)
                if Task.isCancelled { return }
                if fb.error == nil, !fb.models.isEmpty {
                    r = fb
                    droppedQuant = true
                    q = all
                }
            }
            if let error = r.error {
                if rows.isEmpty { phase = .failed(error) }
                return
            }
            catalogRefreshed = true
            var models = r.models
            if q.useCase != .imageGen {
                if ollamaLib == nil { ollamaLib = (try? await client.ollamaLibrary()) ?? [] }
                models += HWFit.ollamaRows(ollamaLib ?? [], vram: r.system?.gpuVramGb ?? 0,
                                           ram: r.system?.totalRamGb ?? 0, search: q.search)
            }
            system = r.system
            rows = models
            refreshVisible()
            var done = key
            done.query = q
            done.query.fresh = false
            done.query.refreshCatalog = false
            loadedKey = done
            phase = .loaded
            if droppedQuant { quant = "" }
            if toggleSystem == nil, let sys = r.system { adoptToggleSystem(sys) }
        } catch {
            if Task.isCancelled { return }
            if rows.isEmpty { phase = .failed(AppModel.describe(error)) }
        }
    }

    /// Downloaded markers and live GPU memory, once per server.
    private func loadServerSide(_ client: OdysseusClient, target: HWTarget) async {
        guard cachedFor != serverKey else { return }
        let key = serverKey
        cachedFor = key
        async let ids = try? client.cachedModelIDs(target)
        async let gpus = try? client.cookbookGPUs(target)
        let (i, g) = await (ids, gpus)
        guard key == serverKey else { return }
        if let i {
            cachedKnown = true
            cachedIDs = i
            cachedShortNames = Set(i.compactMap { $0.split(separator: "/").last.map(String.init) })
        } else { cachedFor = nil }
        liveGPUs = g?.gpus ?? []
    }

    func isDownloaded(_ m: FitModel) -> Bool {
        cachedIDs.contains(m.name) || cachedShortNames.contains(m.shortName)
    }

    func loadTrending(_ client: OdysseusClient, force: Bool = false) async {
        guard force || trendingFor != serverKey || trending == nil else { return }
        trendingFor = serverKey
        trending = .loading
        let sys = try? await client.hwfitSystem(target)
        let backend = (sys?.backend ?? "").lowercased()
        do {
            let r = try await client.hfLatest(vramGB: sys?.gpuVramGb ?? 0)
            var models = r.models ?? []
            if ["rocm", "metal", "mps", "apple", "generic", "cpu"].contains(backend) {
                models = models.filter { !$0.looksAWQLike }
            }
            if models.isEmpty {
                trending = .failed(r.error.map { "Couldn't load trending models (\($0))" } ?? "No trending models found")
            } else {
                trending = .loaded(models)
            }
        } catch { trending = .failed("Failed to load") }
    }

    // MARK: Actions

    func setSort(_ key: HWFit.Sort, ascending: Bool) {
        sort = key
        self.ascending = ascending
        refreshVisible()
    }

    /// Column header click: same column flips direction; a new one starts high-first (VRAM low-first).
    func clickColumn(_ key: HWFit.Sort) {
        if key == sort { setSort(key, ascending: !ascending) } else { setSort(key, ascending: key == .vram) }
    }

    func rescan() {
        resetToggles(clearDismissed: true)
        freshPending = true
        nonce += 1
    }

    func chooseGPU(_ count: Int) {
        if gpuChoiceSet, gpuChoice == count {
            gpuChoice = nil
        } else {
            gpuChoice = count
            // Only nudge the quant when the user already picked one; "All" stays All.
            if !quant.isEmpty {
                quant = count <= 1 || (toggleSystem?.backend ?? "").lowercased() == "rocm" ? "Q4_K_M" : "AWQ-4bit"
            }
        }
        gpuChoiceSet = true
    }

    func chooseGroup(_ index: Int) {
        gpuGroup = index
        defaultGPUChoice()
    }

    func toggleChip(_ key: String) {
        if dismissed.contains(key) { dismissed.remove(key) } else { dismissed.insert(key) }
        resetToggles(clearDismissed: false)
    }

    func removeChip(_ key: String) {
        if key == "manual" { manual = nil; resetToggles(clearDismissed: true); return }
        removed.insert(key)
        dismissed.insert(key)
        resetToggles(clearDismissed: false)
    }

    func applyManual(_ m: HWFitQuery.Manual?) {
        manual = m
        resetToggles(clearDismissed: true)
    }

    // MARK: Internals

    func refreshVisible() {
        let backend = system?.backend
        let platform = (server?.platform ?? system?.platform ?? "").lowercased()
        let apple = useCase == .imageGen && (platform == "darwin" || platform.contains("mac")
            || system?.isAppleSilicon == true || (system?.gpuName ?? "").lowercased().contains("apple")
            || system?.unifiedMemory == true)
        visible = HWFit.filter(HWFit.sorted(rows, by: sort, ascending: ascending), engine: engine,
                               appleImageTarget: apple, systemBackend: backend, windows: windowsTarget)
    }

    private func adoptToggleSystem(_ sys: HWSystem) {
        toggleSystem = sys
        if !gpuChoiceSet { defaultGPUChoice() }
    }

    /// RAM when it's the bigger pool, else every GPU of the active pool.
    private func defaultGPUChoice() {
        guard let sys = toggleSystem else { return }
        let counts = hwfitValidGPUCounts(poolSize: poolSize(sys))
        gpuChoice = (sys.totalRamGb ?? 0) > (sys.gpuVramGb ?? 0) ? 0 : counts.last
        gpuChoiceSet = gpuChoice != nil
    }

    func poolSize(_ sys: HWSystem) -> Int {
        let groups = sys.gpuGroups ?? []
        return groups.indices.contains(gpuGroup) ? groups[gpuGroup].count ?? sys.totalGPUs : sys.totalGPUs
    }

    private func resetToggles(clearDismissed: Bool) {
        if clearDismissed { dismissed = []; removed = [] }
        toggleSystem = nil
        gpuChoice = nil
        gpuChoiceSet = false
        gpuGroup = 0
        freshPending = true
    }

    private func serverChanged() {
        resetToggles(clearDismissed: true)
        freshPending = false
        rows = []
        visible = []
        system = nil
        selectedID = nil
        cachedIDs = []
        cachedKnown = false
        cachedShortNames = []
        liveGPUs = []
        cachedFor = nil
        phase = .idle
        if trendingOpen { trending = nil }
    }

    private static func savedContextIndex() -> Int {
        guard let v = UserDefaults.standard.object(forKey: "hwfit_target_context_v1") as? Int else { return 3 }
        return HWFit.contextPresets.firstIndex(of: v) ?? 3
    }

    private static func savedManual() -> HWFitQuery.Manual? {
        UserDefaults.standard.data(forKey: "hwfit_manual_hardware_v1").flatMap { try? JSONDecoder().decode(HWFitQuery.Manual.self, from: $0) }
    }
}

enum Pasteboard {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
