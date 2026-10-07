import Foundation
import OdysseusKit

/// A saved serve config (web `cookbook-presets`, synced as cookbook state `presets`).
struct ServePreset: Identifiable {
    var index: Int
    var label: String
    var model: String
    var name: String
    var cmd: String
    var fields: ServeFields
    var manualCommand: String?
    var favorite: Bool
    var confirmedWorking: Bool
    var id: Int { index }
}

/// Serve presets: save / apply / favourite / delete (cookbookServe.js:2339-2611).
extension CookbookServeModel {
    nonisolated static let maxPresetsPerModel = 5

    /// Web `_presetsForModel`: same repo, or the same short name.
    func presets(for repo: String) -> [ServePreset] {
        let short = repo.split(separator: "/").last.map(String.init) ?? repo
        let all = (state["presets"]?.arrayValue ?? []).enumerated().compactMap { i, v -> ServePreset? in
            let model = v["model"]?.stringValue ?? "", name = v["name"]?.stringValue ?? ""
            guard model == repo || name == repo || model.split(separator: "/").last.map(String.init) == short || name == short
            else { return nil }
            return ServePreset(index: i, label: v["label"]?.stringValue ?? "Unnamed", model: model, name: name,
                               cmd: v["cmd"]?.stringValue ?? "", fields: ServeFields(json: v["fields"]),
                               manualCommand: v["fields"]?["_manual_cmd"]?.stringValue,
                               favorite: v["favorite"]?.boolValue ?? false, confirmedWorking: v["confirmedWorking"]?.boolValue ?? false)
        }
        return all.filter(\.favorite) + all.filter { !$0.favorite }
    }

    static func normalized(_ cmd: String) -> String {
        cmd.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Nil when saved; otherwise why not (duplicate / cap).
    func savePreset(label: String, model m: CachedModel, fields f: ServeFields, command: String, manual: Bool) async -> String? {
        let cmd = ServeCommand.normalizeForLaunch(command)
        let existing = presets(for: m.repoId)
        if let dup = existing.first(where: { Self.normalized($0.cmd) == Self.normalized(cmd) }) {
            return "This config is already saved as \"\(dup.label)\"."
        }
        if existing.count >= Self.maxPresetsPerModel { return "Max \(Self.maxPresetsPerModel) saves per model" }
        var fields = f.json.objectValue ?? [:]
        if manual { fields["_manual_cmd"] = .string(cmd) }
        let preset: JSONValue = .object([
            "name": .string(m.shortName), "model": .string(m.repoId), "cmd": .string(cmd),
            "remoteHost": .string(target.host), "port": .string(f["port"].isEmpty ? "8000" : f["port"]),
            "label": .string(label), "fields": .object(fields),
        ])
        await mutateState { st in st["presets"] = .array((st["presets"]?.arrayValue ?? []) + [preset]) }
        notice = ("Saved \"\(label)\"", false)
        return nil
    }

    func deletePreset(_ p: ServePreset) async {
        await mutatePreset(p) { _ in nil }
    }

    func toggleFavorite(_ p: ServePreset) async {
        await mutatePreset(p) { v in
            guard var o = v.objectValue else { return v }
            o["favorite"] = .bool(!(o["favorite"]?.boolValue ?? false))
            return .object(o)
        }
    }

    /// Edits the preset at its index after re-reading state, checking it's still the same one.
    private func mutatePreset(_ p: ServePreset, _ change: @escaping (JSONValue) -> JSONValue?) async {
        await mutateState { st in
            var list = st["presets"]?.arrayValue ?? []
            guard list.indices.contains(p.index), list[p.index]["cmd"]?.stringValue == p.cmd,
                  list[p.index]["label"]?.stringValue ?? "Unnamed" == p.label else { return }
            if let next = change(list[p.index]) { list[p.index] = next } else { list.remove(at: p.index) }
            st["presets"] = .array(list)
        }
    }
}
