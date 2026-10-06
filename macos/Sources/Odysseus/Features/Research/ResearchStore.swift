import Foundation
import Observation
import OdysseusKit

/// The research job queue (web: static/js/research/jobs.js). One shared instance so
/// queued jobs and live streams survive switching to another screen, as the web's
/// module-level `_jobs` survives closing the panel.
@MainActor @Observable
final class ResearchStore {
    enum Status: String { case queued, running, done, error, cancelled }

    struct Job: Identifiable {
        var id: String
        var query: String
        var options: ResearchOptions
        var status: Status
        var progress = ResearchProgress()
        var startedAt: Date?
        var finishedAt: Date?
        var errorMessage: String?
        var modelName: String?
        var endpointName: String?
        var sourceCount: Int?
        var thumbnail: String?
        var category: String { options.category ?? "" }
        var fromLibrary = false
        var synapse = SynapseGraph()

        var elapsed: TimeInterval {
            guard let startedAt else { return 0 }
            return (finishedAt ?? .now).timeIntervalSince(startedAt)
        }
    }

    private static var instance: ResearchStore?
    static func shared(_ client: OdysseusClient) -> ResearchStore {
        if let instance { return instance }
        let store = ResearchStore(client: client)
        instance = store
        return store
    }

    private(set) var jobs: [Job] = []
    /// Saved reports on disk (the header's "N research" chip).
    private(set) var libraryTotal = 0
    @ObservationIgnored private let client: OdysseusClient
    @ObservationIgnored private var streams: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingCounter = 0

    private init(client: OdysseusClient) { self.client = client }

    // MARK: Dismissed (jobs.js _DISMISSED_KEY): cleared items stay out of the panel.

    private static let dismissedKey = "odysseus-research-dismissed"
    private var dismissed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.dismissedKey) }
    }

    // MARK: Sync with the server

    /// Adopt running jobs started elsewhere (agent, web) and list finished reports.
    func refresh(library: Bool = true) async {
        if let active = try? await client.activeResearch() {
            for task in active where !jobs.contains(where: { $0.id == task.sessionId }) {
                var job = Job(id: task.sessionId, query: task.query, options: .init(), status: .running,
                              progress: task.progress ?? .init(),
                              startedAt: task.startedAt.map { Date(timeIntervalSince1970: $0) } ?? .now)
                job.synapse.apply(job.progress)
                jobs.append(job)
                connect(job.id)
            }
        }
        guard library, let lib = try? await client.researchLibrary(limit: 20) else { return }
        libraryTotal = lib.total
        let hidden = dismissed
        for item in lib.research where item.status ?? "done" == "done" && !hidden.contains(item.id) {
            let started = item.startedAt.map { Date(timeIntervalSince1970: $0) }
            let finished = item.completedAt.map { Date(timeIntervalSince1970: $0) }
            if let i = jobs.firstIndex(where: { $0.id == item.id }) {
                jobs[i].sourceCount = item.sourceCount ?? jobs[i].sourceCount
                if let t = item.thumbnail, !t.isEmpty { jobs[i].thumbnail = t }
                if jobs[i].options.category == nil, let c = item.category, !c.isEmpty { jobs[i].options.category = c }
                continue
            }
            jobs.append(Job(id: item.id, query: item.query,
                            options: .init(maxRounds: item.rounds?.intValue ?? 0, category: item.category.flatMap { $0.isEmpty ? nil : $0 }),
                            status: .done, startedAt: started, finishedAt: finished, sourceCount: item.sourceCount,
                            thumbnail: item.thumbnail, fromLibrary: true))
        }
    }

    // MARK: Queue

    @discardableResult
    func add(_ query: String, options: ResearchOptions, endpointName: String?) -> String {
        pendingCounter += 1
        let id = "pending-\(pendingCounter)"
        jobs.append(Job(id: id, query: query, options: options, status: .queued, modelName: options.model,
                        endpointName: endpointName))
        return id
    }

    func start(_ query: String, options: ResearchOptions, endpointName: String?) async {
        await launch(add(query, options: options, endpointName: endpointName))
    }

    func startQueued(_ id: String) async { await launch(id) }

    var queuedCount: Int { jobs.count(where: { $0.status == .queued }) }

    /// Running + queued jobs: the sidebar's research indicator (web panel.js `_syncResearchRail`).
    var runningCount: Int { jobs.count(where: { $0.status == .running || $0.status == .queued }) }
    /// Jobs that failed since launch (the web rail turns red).
    var errorCount: Int { jobs.count(where: { $0.status == .error }) }
    /// "R2"-style round of the first running job, for the indicator's label.
    var runningRound: Int? { jobs.first { $0.status == .running }?.progress.round }

    /// A report another screen asked to open (chat `#research-<id>` links, tasks, notifications).
    /// `ResearchView` opens it and clears this.
    var pendingReport: String?

    func openReport(_ id: String) { pendingReport = id }

    @ObservationIgnored private var monitorTask: Task<Void, Never>?

    /// Adopt research started elsewhere even while the Research screen is closed
    /// (web jobs.js: poll /api/research/active every 20s). Idempotent.
    func monitor() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(library: false)
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    /// "Start All": every queued job at once, or one after another (jobs.js startAllQueued[Sequential]).
    func startAll(sequential: Bool) async {
        let ids = jobs.filter { $0.status == .queued }.map(\.id)
        if sequential {
            for id in ids {
                guard let real = await launch(id) else { continue }
                await streams[real]?.value
            }
        } else {
            await withTaskGroup(of: Void.self) { group in for id in ids { group.addTask { _ = await self.launch(id) } } }
        }
    }

    func retry(_ id: String) async {
        guard let i = index(id) else { return }
        jobs[i].status = .queued
        jobs[i].progress = .init()
        jobs[i].errorMessage = nil
        jobs[i].startedAt = nil
        jobs[i].finishedAt = nil
        jobs[i].synapse = SynapseGraph()
        await launch(id)
    }

    func cancel(_ id: String) async {
        guard let i = index(id) else { return }
        if jobs[i].status == .queued { jobs[i].status = .cancelled; return }
        _ = try? await client.cancelResearch(id)
        finish(id, .cancelled)
    }

    func remove(_ id: String) {
        guard let i = index(id) else { return }
        if jobs[i].status == .done { dismissed.insert(id) }
        streams.removeValue(forKey: id)?.cancel()
        jobs.remove(at: i)
    }

    func clearAll() {
        dismissed.formUnion(jobs.filter { $0.status == .done }.map(\.id))
        streams.values.forEach { $0.cancel() }
        streams = [:]
        jobs = []
    }

    func delete(_ id: String) async throws {
        try await client.deleteResearch(id)
        if let i = index(id) { jobs.remove(at: i) }
        libraryTotal = max(0, libraryTotal - 1)
    }

    // MARK: Running

    /// Starts a queued job; returns its server id, or nil on failure.
    @discardableResult
    private func launch(_ id: String) async -> String? {
        guard let i = index(id), jobs[i].status == .queued else { return nil }
        let job = jobs[i]
        jobs[i].status = .running
        jobs[i].startedAt = .now
        do {
            let sessionID = try await client.startResearch(query: job.query, options: job.options)
            guard let j = index(id) else { return nil }
            jobs[j].id = sessionID
            connect(sessionID)
            return sessionID
        } catch {
            if let j = index(id) {
                jobs[j].status = .error
                jobs[j].errorMessage = AppModel.describe(error)
                jobs[j].finishedAt = .now
            }
            return nil
        }
    }

    /// Follows the SSE progress stream; if it drops while running, polls status
    /// every 2s like jobs.js `_pollFallback`.
    private func connect(_ id: String) {
        streams[id]?.cancel()
        streams[id] = Task { [client] in
            do {
                for try await p in try await client.researchStream(id) {
                    if p.status == "not_found" { finish(id, .error); return }
                    apply(p, to: id)
                    if p.final == true {
                        finish(id, Status(rawValue: p.status ?? "") ?? .error, error: p.error)
                        return
                    }
                }
            } catch {}
            while !Task.isCancelled, index(id).map({ jobs[$0].status == .running }) == true {
                try? await Task.sleep(for: .seconds(2))
                guard let s = try? await client.researchStatus(id) else { finish(id, .error); return }
                if let p = s.progress { apply(p, to: id) }
                if s.status != "running" { finish(id, Status(rawValue: s.status) ?? .error); return }
            }
        }
    }

    private func apply(_ p: ResearchProgress, to id: String) {
        guard let i = index(id) else { return }
        jobs[i].progress = p
        if jobs[i].modelName == nil, let m = p.model { jobs[i].modelName = m }
        if p.phase == "error", let m = p.message { jobs[i].errorMessage = m }
        jobs[i].synapse.apply(p)
    }

    private func finish(_ id: String, _ status: Status, error: String? = nil) {
        guard let i = index(id), jobs[i].status == .running else { return }
        jobs[i].status = status
        jobs[i].finishedAt = .now
        if let error { jobs[i].errorMessage = error }
        jobs[i].synapse.completed = status == .done
        streams[id] = nil
        if status == .done {
            Task { [client] in
                if let r = try? await client.researchResult(id), let j = index(id) {
                    jobs[j].sourceCount = r.sources?.count ?? 0
                    jobs[j].thumbnail = r.sources?.lazy.compactMap { $0.image ?? $0.ogImage }.first
                    if jobs[j].options.category == nil, let c = r.category, !c.isEmpty { jobs[j].options.category = c }
                }
                libraryTotal += 1
            }
        }
    }

    private func index(_ id: String) -> Int? { jobs.firstIndex { $0.id == id } }

    // MARK: Labels (jobs.js formatElapsed / formatPhase)

    static func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    static func phase(_ p: ResearchProgress, maxRounds: Int) -> String {
        guard let phase = p.phase else { return "Starting..." }
        let rn = p.round.map { maxRounds > 0 ? "Round \($0)/\(maxRounds): " : "Round \($0): " } ?? ""
        switch phase {
        case "probing": return "Probing model..."
        case "planning": return "Planning research strategy..."
        case "searching": return "\(rn)Searching (\(p.queries ?? 0) queries)"
        case "reading": return "\(rn)Reading \(p.totalSources ?? 0) sources"
        case "analyzing": return "\(rn)Analyzing \(p.totalFindings ?? 0) findings"
        case "writing": return "Writing report -- \(p.totalSources ?? 0) sources"
        default: return p.message ?? phase
        }
    }
}
