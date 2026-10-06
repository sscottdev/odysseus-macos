import OdysseusKit
import SwiftUI

// Serve-form helpers beside the main form: the GPU probe with per-process kill
// (cookbookServe.js:2769-3020, POST /api/cookbook/kill-pid), the context-fit
// estimate (cookbookServe.js:1936-2075, GET /api/hwfit/profiles) and saved
// configs (cookbookServe.js:2461-2611).

/// Live GPU memory and the processes holding it, with TERM / KILL per PID.
struct GPUProbeList: View {
    let probe: ServeGPUProbe
    let target: ServeTarget
    let client: OdysseusClient
    let reprobe: () async -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var note: String?
    @State private var forceKill: ServeGPUProbe.Process?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            if let err = probe.error, (probe.gpus ?? []).isEmpty {
                Text(err).font(.ody(10)).foregroundStyle(p.accent)
            }
            ForEach(Array((probe.gpus ?? []).enumerated()), id: \.offset) { _, g in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill((g.processes ?? []).isEmpty && g.busy != true ? Color.green : Color.orange).frame(width: 6, height: 6)
                        Text("GPU \(g.index ?? 0)").font(.ody(10, .semibold))
                        Text(g.name ?? "").font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                        Spacer()
                        Text(Self.summary(g)).font(.ody(10)).foregroundStyle(p.muted).monospacedDigit()
                    }
                    ForEach(g.processes ?? []) { proc in
                        HStack(spacing: 6) {
                            Text("#\(proc.pid ?? 0)").font(.ody(10)).monospacedDigit()
                            Text(proc.name ?? "process").font(.ody(10)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(CookbookTools.gb(fromMb: proc.usedMb)).font(.ody(10)).foregroundStyle(p.muted)
                            OdyButton("Kill") { Task { await kill(proc, "TERM") } }.help("Send SIGTERM")
                            OdyButton("!") { forceKill = proc }.help("Force kill (SIGKILL)")
                        }
                        .padding(.leading, 12)
                    }
                }
            }
            if let note { Text(note).font(.ody(10)).foregroundStyle(p.muted) }
        }
        .padding(8)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
        .confirmationDialog("Force kill PID \(forceKill?.pid ?? 0)?", isPresented: Binding(
            get: { forceKill != nil }, set: { if !$0 { forceKill = nil } }), presenting: forceKill) { proc in
            Button("Force kill", role: .destructive) { Task { await kill(proc, "KILL") } }
            Button("Cancel", role: .cancel) {}
        } message: { proc in
            Text("SIGKILL \(proc.name ?? "the process") on \(target.host.isEmpty ? "this machine" : target.host). Unsaved work in it is lost.")
        }
    }

    static func summary(_ g: ServeGPUProbe.GPU) -> String {
        var parts: [String] = []
        if let free = g.freeMb, let total = g.totalMb, total > 0 {
            parts.append(String(format: "%.1f / %.1f GB free", free / 1024, total / 1024))
        }
        if let u = g.utilPct { parts.append("\(Int(u))% util") }
        if let gtt = g.gttUsedMb, gtt > 512, g.unifiedMemory != true { parts.append(String(format: "spilling %.1f GB", gtt / 1024)) }
        return parts.joined(separator: " · ")
    }

    private func kill(_ proc: ServeGPUProbe.Process, _ signal: String) async {
        guard let pid = proc.pid else { return }
        do {
            let r = try await client.cookbookKillPID(pid, signal: signal, host: target.host, sshPort: target.sshPort)
            note = r.ok == true ? "Sent \(signal) to \(pid)." : "Kill failed: \(r.error ?? "unknown error")"
            try? await Task.sleep(for: .seconds(1.2))
            await reprobe()
        } catch {
            note = "Kill failed: \(AppModel.describe(error))"
        }
    }
}

extension ServeForm {
    /// Model facts for the estimate: profile weights, else the chosen GGUF's size, else the cached size.
    static func fitInputs(_ m: CachedModel, fields f: ServeFields, profile: ServeProfiles?) -> CookbookTools.FitInputs {
        let gib = 1_073_741_824.0
        let gguf = m.runnableGGUFs.first { $0.relPath == f["gguf_file"] }?.sizeBytes ?? 0
        let weights = (profile?.modelWeightsGb ?? 0) > 0 ? profile!.modelWeightsGb! : (m.sizeBytes ?? 0) / gib
        let llama = ["llamacpp", "ollama"].contains(f["backend"])
        return .init(name: [m.repoId, m.quant ?? ""].joined(separator: " "),
                     weightsGB: llama && gguf > 0 ? gguf / gib : weights,
                     ctxMax: profile?.modelCtxMax ?? 0, balancedProfileCtx: profile?.balancedCtx)
    }
}

/// "Save" + the saved-configs menu for one model.
struct ServePresetsControl: View {
    let model: CookbookServeModel
    let cached: CachedModel
    let fields: ServeFields
    let command: String
    let manual: Bool
    let apply: (ServePreset) -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var naming = false
    @State private var label = ""
    @State private var refusal: String?

    var body: some View {
        let list = model.presets(for: cached.repoId)
        HStack(spacing: 4) {
            OdyButton("Save") { label = ""; naming = true }
                .help("Save this config so you can recall it later")
                .popover(isPresented: $naming, arrowEdge: .bottom) { namePopover }
            if !list.isEmpty {
                Menu {
                    ForEach(list) { p in
                        Menu((p.favorite ? "★ " : "") + p.label + (p.confirmedWorking ? " ✓" : "")) {
                            Button("Load") { apply(p) }
                            Button(p.favorite ? "Unpin" : "Pin to top") { Task { await model.toggleFavorite(p) } }
                            Divider()
                            Button("Delete", role: .destructive) { Task { await model.deletePreset(p) } }
                        }
                    }
                } label: {
                    Text("\(list.count) ▾").font(.ody(11))
                        .padding(.horizontal, 8).frame(height: 26)
                        .background(theme.palette.tint(6), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.palette.border))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Saved configs")
                .accessibilityLabel("Saved configs")
            }
        }
        .alert(refusal ?? "", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private var namePopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name this config so you can recall it later.").font(.ody(11))
            OdyField("e.g. LoRA, 8-bit, fast", text: $label).onSubmit(save)
            HStack {
                Spacer()
                OdyButton("Cancel") { naming = false }
                OdyButton("Save", prominent: true, action: save)
                    .disabled(label.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12).frame(width: 280)
    }

    private func save() {
        let name = label.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        naming = false
        Task {
            if let why = await model.savePreset(label: name, model: cached, fields: fields, command: command, manual: manual) {
                refusal = why
            }
        }
    }
}
