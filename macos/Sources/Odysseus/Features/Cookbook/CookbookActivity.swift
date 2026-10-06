import Foundation
import Observation
import OdysseusKit

/// Background Cookbook status (web `_startBackgroundMonitor` / `_pollBackgroundStatus`,
/// cookbookRunning.js:4041-4392): polls task status while the Cookbook screen is closed,
/// toasts when a serve turns ready / a download finishes / something fails, remembers a
/// ready serve's config as a confirmed-working preset, and exposes a short summary
/// for a sidebar indicator.
///
/// The app shell reads `CookbookActivity.shared.summary` for the sidebar and calls
/// `start(_:)` once connected; the Cookbook screen also starts it.
@MainActor @Observable
final class CookbookActivity {
    static let shared = CookbookActivity()

    private(set) var summary = CookbookActivitySummary([])
    /// True while something is running/ready or has failed (web `.cookbook-notif-active`).
    var isActive: Bool { summary.active > 0 || summary.errors > 0 }

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var seen: [String: String] = [:]
    @ObservationIgnored private var primed = false

    func start(_ client: OdysseusClient) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll(client)
                // Web: every 10s while tasks are live; idle checks are cheap but rarer.
                try? await Task.sleep(for: .seconds(self.isActive ? 10 : 30))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil }

    private func poll(_ client: OdysseusClient) async {
        guard let rows = try? await client.runningTaskStatuses() else { return }
        summary = CookbookActivitySummary(rows)
        defer { primed = true }
        for r in rows {
            let before = seen[r.sessionId]
            seen[r.sessionId] = r.status
            guard primed, before != r.status else { continue }
            let name = r.model.map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? r.sessionId
            switch (r.type, r.status) {
            case ("serve", "ready"):
                Toast.show("\(name) is ready", style: .success)
                await rememberWorkingConfig(r.sessionId, client: client)
            case ("download", "completed"):
                Toast.show("Downloaded \(name)", style: .success)
            case (_, "error"):
                Toast.show("Cookbook: \(name) failed — open Cookbook → Active for the diagnosis", style: .error, duration: 6)
            default:
                break
            }
        }
    }

    /// Web `_autoSaveWorkingConfig`: mark the matching preset confirmed, or save one (max 5 per model).
    private func rememberWorkingConfig(_ sessionId: String, client: OdysseusClient) async {
        guard var st = (try? await client.cookbookStateJSON())?.objectValue,
              let task = st["tasks"]?.arrayValue?.first(where: { $0["sessionId"]?.stringValue == sessionId }),
              let repo = task["payload"]?["repo_id"]?.stringValue,
              let cmd = task["payload"]?["_cmd"]?.stringValue, !cmd.isEmpty else { return }
        var presets = st["presets"]?.arrayValue ?? []
        let short = repo.split(separator: "/").last.map(String.init) ?? repo
        let mine = presets.indices.filter {
            let m = presets[$0]["model"]?.stringValue ?? ""
            return m == repo || m.split(separator: "/").last.map(String.init) == short
        }
        let norm = CookbookServeModel.normalized(cmd)
        if let i = mine.first(where: { CookbookServeModel.normalized(presets[$0]["cmd"]?.stringValue ?? "") == norm }) {
            guard presets[i]["confirmedWorking"]?.boolValue != true, var o = presets[i].objectValue else { return }
            o["confirmedWorking"] = .bool(true)
            presets[i] = .object(o)
        } else {
            guard mine.count < CookbookServeModel.maxPresetsPerModel else { return }
            let fields = task["payload"]?["_fields"]
            presets.append(.object([
                "name": .string(short), "model": .string(repo), "cmd": .string(cmd),
                "remoteHost": task["remoteHost"] ?? .string(""), "port": .string(ServeCommand.port(of: cmd)),
                "label": .string("Working config"), "fields": fields ?? .object([:]),
                "confirmedWorking": .bool(true), "autoSaved": .bool(true),
            ]))
        }
        st["presets"] = .array(presets)
        if var env = st["env"]?.objectValue {
            for k in ["hfTokenConfigured", "hfTokenMasked", "hostPlatform"] { env[k] = nil }
            st["env"] = .object(env)
        }
        try? await client.saveCookbookStateJSON(.object(st))
    }
}
