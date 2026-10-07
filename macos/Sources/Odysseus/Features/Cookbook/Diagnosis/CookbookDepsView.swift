import AppKit
import OdysseusKit
import SwiftUI

/// The Cookbook Dependencies panel (web: cookbook.js `_fetchDependencies` +
/// cookbook-deps-recipes.js): what's installed on the selected server, with
/// install/update actions for pip, brew/OS packages and per-backend recipes,
/// each streaming its output under the row.
struct CookbookDepsView: View {
    let model: AppModel
    /// Package to scroll to and highlight (diagnosis "Open Dependencies").
    var focus: String? = nil
    /// Server to select first (quick-run hand-off); "" = local.
    var focusHost: String? = nil

    @Environment(ThemeStore.self) private var theme
    @State private var packages: LoadState<[DepPackage]> = .loading
    @State private var servers: [DiagServer] = []
    @State private var serverHost = ""
    @State private var runs: [String: DiagCommandRun] = [:]
    @State private var openRecipes: Set<String> = []
    @State private var cachedModels: [String] = []
    @State private var flash: String?
    /// Pending llama.cpp rebuild confirmation: true = also update the source.
    @State private var rebuild: Bool?

    private var server: DiagServer? { servers.first { $0.host == serverHost } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SectionHeader("Dependencies")
                Spacer()
                Text("Server").font(.ody(10)).foregroundStyle(theme.palette.muted)
                Picker("Server", selection: $serverHost) {
                    Text("Local").tag("")
                    ForEach(servers) { s in Text(s.label).tag(s.host) }
                }
                .labelsHidden().fixedSize().font(.ody(11))
                OdyIconButton(symbol: "arrow.clockwise", label: "Refresh packages") { Task { await load() } }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Loadable(state: packages, retry: { Task { await load() } }) { pkgs in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(sections(pkgs), id: \.title) { section in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(section.title).font(.ody(11, .semibold))
                                    Text(section.note).font(.ody(10)).foregroundStyle(theme.palette.muted)
                                }
                                .padding(.top, 10).padding(.horizontal, 2)
                                ForEach(section.items) { pkg in row(pkg).id(pkg.name) }
                            }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 20)
                    }
                    .onAppear { scroll(to: pkgs, proxy) }
                }
            }
        }
        .confirmationDialog(rebuild == true ? "Update llama.cpp source and rebuild?" : "Rebuild llama.cpp?",
                            isPresented: Binding(get: { rebuild != nil }, set: { if !$0 { rebuild = nil } }),
                            titleVisibility: .visible) {
            Button(rebuild == true ? "Update + rebuild" : "Rebuild") {
                let update = rebuild == true, s = server
                start("llama_cpp", update ? "Updating llama.cpp source" : "Clearing llama.cpp build") { run in
                    await run.once {
                        try await model.client.cookbookRebuildEngine(host: s?.host ?? "", sshPort: s?.port ?? "", updateSource: update)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the Cookbook-built llama-server on \(server?.label ?? "this machine"). Re-launch the serve task to rebuild it.")
        }
        .task {
            servers = (try? await model.client.diagnosisServers()) ?? []
            if let focusHost, focusHost.isEmpty || servers.contains(where: { $0.host == focusHost }) { serverHost = focusHost }
        }
        .task(id: serverHost) {
            await load()
            cachedModels = (try? await model.client.diagnosisCachedModels(server: server)) ?? []
        }
    }

    private func load(quiet: Bool = false) async {
        if !quiet { packages = .loading }
        do { packages = .loaded(try await model.client.dependencyPackages(server: server)) }
        catch { if !quiet { packages = .failed(AppModel.describe(error)) } }
    }

    private func scroll(to pkgs: [DepPackage], _ proxy: ScrollViewProxy) {
        guard let wanted = focus?.lowercased(), !wanted.isEmpty,
              let hit = pkgs.first(where: {
                  let name = $0.name.lowercased(), pip = ($0.pip ?? "").lowercased()
                  return name == wanted || pip.contains(wanted) || wanted.contains(name)
              }) else { return }
        flash = hit.name
        if focusHost != nil { openRecipes.insert(hit.name) }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(Motion.fast) { proxy.scrollTo(hit.name, anchor: .center) }
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(Motion.fast) { flash = nil }
        }
    }

    // MARK: Sections (web: _appDepsHtml / _serverDepsHtml)

    private static let categoryOrder = ["System", "Tools", "Image", "LLM", "Audio", "Other"]
    private static let packageOrder: [String: [String]] = [
        "System": ["tmux", "docker"], "Tools": ["hf_transfer"], "LLM": ["llama_cpp", "sglang", "vllm", "mlx_lm"],
        "Image": ["diffusers", "krea_diffusers", "transformers", "sam_mask", "mflux", "boogu_image_mlx", "mlx_vlm"],
    ]
    private static let serverNotes = ["System": "OS tools needed for background tasks.",
                                      "LLM": "Text model serving engines and download helpers.",
                                      "Tools": "Browser and assistant utilities.",
                                      "Image": "Diffusers and shared image tooling."]
    private static let appNotes = ["LLM": "Local app model helpers.", "Image": "Editor image tools.",
                                   "Tools": "Browser and assistant utilities."]
    static let mlxImage: Set<String> = ["mflux", "boogu_image_mlx", "mlx_vlm"]

    private func sections(_ pkgs: [DepPackage]) -> [(title: String, note: String, items: [DepPackage])] {
        func grouped(_ items: [DepPackage], prefix: String, notes: [String: String]) -> [(title: String, note: String, items: [DepPackage])] {
            let byCat = Dictionary(grouping: items) { Self.categoryOrder.contains($0.category ?? "") ? $0.category! : "Other" }
            return Self.categoryOrder.compactMap { cat in
                guard let list = byCat[cat], !list.isEmpty else { return nil }
                let order = Self.packageOrder[cat] ?? []
                let sorted = list.sorted {
                    let a = order.firstIndex(of: $0.name) ?? 999, b = order.firstIndex(of: $1.name) ?? 999
                    return a != b ? a < b : $0.name < $1.name
                }
                return (prefix + cat, notes[cat] ?? "", sorted)
            }
        }
        let visible = pkgs.filter(\.isVisible)
        let app = server == nil ? grouped(visible.filter(\.isLocal), prefix: "Odysseus app · ", notes: Self.appNotes) : []
        return app + grouped(visible.filter { !$0.isLocal }, prefix: "", notes: Self.serverNotes)
    }

    // MARK: Row (web: _depRow)

    @ViewBuilder private func row(_ pkg: DepPackage) -> some View {
        let p = theme.palette
        let hasRecipe = DepRecipe.backends.contains(pkg.name)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(pkg.name).font(.ody(12, .semibold))
                        if Self.mlxImage.contains(pkg.name) { DiagTag(text: "Apple Silicon only") }
                    }
                    if let desc = pkg.desc { Text(desc).font(.ody(10)).foregroundStyle(p.fg.opacity(0.5)) }
                    if let note = pkg.statusNote { Text(note).font(.ody(10)).foregroundStyle(p.fg.opacity(0.65)) }
                    if pkg.isInstalled, pkg.pipUpdateAvailable == false, let note = pkg.updateNote {
                        Text(note).font(.ody(10)).foregroundStyle(p.fg.opacity(0.55))
                    }
                }
                .textSelection(.enabled)
                Spacer(minLength: 8)
                if pkg.isInstalled, ["vllm", "sglang"].contains(pkg.name), let pip = pkg.pip {
                    DiagButton(title: "Reinstall", busy: runs[pkg.name]?.running == true) {
                        stream(pkg.name, "Reinstalling \(pkg.name)", pipCommand(pip, force: true))
                    }
                    .help("Force-reinstall \(pkg.name) (pulls a matching torch)")
                }
                if pkg.isInstalled, pkg.name == "llama_cpp" {
                    Menu {
                        Button("Rebuild") { rebuild = false }
                        Button("Update source + rebuild") { rebuild = true }
                    } label: {
                        Text("Rebuild").font(.ody(11))
                    }
                    .menuStyle(.button).fixedSize()
                    .help("Clear the cached llama.cpp build so the next serve recompiles (picks up CUDA/HIP if now present)")
                }
                if let missing = pkg.buildDepsMissing, !missing.isEmpty {
                    DiagButton(title: "Install build deps", busy: runs[pkg.name]?.running == true) {
                        start(pkg.name, "Installing \(missing.joined(separator: ", "))") { run in
                            await run.once { try await model.client.installSystemDeps(missing, server: server) }
                        }
                    }
                    .help("Install \(missing.joined(separator: ", ")) via the OS package manager (needs passwordless sudo or root)")
                }
                if let cat = pkg.category { DiagTag(text: cat) }
                status(pkg)
                if hasRecipe {
                    OdyIconButton(symbol: openRecipes.contains(pkg.name) ? "chevron.up" : "chevron.down",
                                  label: "Install recipes for \(pkg.name)") {
                        withAnimation(Motion.fast) {
                            if openRecipes.contains(pkg.name) { openRecipes.remove(pkg.name) } else { openRecipes.insert(pkg.name) }
                        }
                    }
                }
            }
            if pkg.partial == true, pkg.partialAction == "reinstall_llama_cpp_cuda" {
                HStack(spacing: 6) {
                    Text(pkg.partialReason ?? "Installed CPU-only — GPU detected on this target. Upgrade for ~10× faster inference.")
                        .font(.ody(11)).frame(maxWidth: .infinity, alignment: .leading)
                    DiagButton(title: "Install GPU wheel", prominent: true) { stream(pkg.name, "Installing GPU wheel", Self.gpuWheel) }
                    DiagButton(title: "Copy command", symbol: "doc.on.doc") { DiagPasteboard.copy(Self.gpuWheel) }
                }
                .padding(8)
                .background(p.accent.opacity(0.1), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.4)))
            }
            if hasRecipe, openRecipes.contains(pkg.name) {
                RecipePanel(backend: pkg.name, models: cachedModels, server: server,
                            busy: runs[pkg.name]?.running == true) { command in
                    stream(pkg.name, "Running \(pkg.name) setup", command)
                }
            }
            if let run = runs[pkg.name] { DiagRunView(run: run) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(p.panel, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(flash == pkg.name ? p.accent : p.border, lineWidth: flash == pkg.name ? 2 : 1))
    }

    /// The status control on the right (web: _statusTag).
    @ViewBuilder private func status(_ pkg: DepPackage) -> some View {
        let busy = runs[pkg.name]?.running == true
        if pkg.isInstalled {
            let update: (() -> Void)? =
                pkg.isSystem ? pkg.updateCmd.map { cmd in { stream(pkg.name, "Updating \(pkg.name)", remote(cmd)) } }
                : (pkg.pipUpdateAvailable == false && pkg.name != "llama_cpp") ? nil
                : pkg.pip.flatMap { $0.isEmpty ? nil : $0 }.map { pip in { install(pkg, pip: pip, upgrade: true) } }
            if let update {
                Menu {
                    Button("Update", action: update)
                } label: { DiagTag(text: busy ? "Updating…" : "Installed ▾", style: .ok) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Installed — click for actions")
            } else {
                DiagTag(text: "Installed", style: .ok).help(pkg.updateNote ?? pkg.statusNote ?? "Found on the selected server")
            }
        } else if pkg.isSystem {
            if pkg.applicable != false, pkg.name == "tmux" {
                DiagButton(title: "Install", prominent: true, busy: busy) {
                    start(pkg.name, "Installing tmux") { run in
                        await run.once { try await model.client.installSystemDeps(["tmux"], server: server) }
                    }
                }
                .help(pkg.installHint ?? "Install this OS package on the selected server.")
            } else if pkg.applicable != false, let cmd = pkg.installCmd {
                DiagButton(title: "Install", prominent: true, busy: busy) { stream(pkg.name, "Installing \(pkg.name)", remote(cmd)) }
                    .help(pkg.installHint ?? cmd)
            } else {
                DiagTag(text: pkg.applicable == false ? "N/A" : "Missing")
                    .help(pkg.installHint ?? "Install this OS package on the selected server.")
            }
        } else if let pip = pkg.pip, !pip.isEmpty {
            DiagButton(title: "Install", prominent: true, busy: busy) { install(pkg, pip: pip, upgrade: false) }
        } else {
            DiagTag(text: "Missing").help(pkg.installHint ?? "")
        }
    }

    // MARK: Actions

    private static let gpuWheel = #"CMAKE_ARGS="-DGGML_CUDA=on" python3 -m pip install --user --break-system-packages --force-reinstall --no-cache-dir "llama-cpp-python[server]" --extra-index-url https://abetlen.github.io/llama-cpp-python/whl/cu124"#

    private func remote(_ command: String) -> String { server?.ssh(command) ?? command }

    /// cookbook.js `_installDep`: always `python -m pip`, venv python when configured,
    /// `--user` (plus `--break-system-packages` off macOS) only outside an env.
    private func pipCommand(_ pip: String, upgrade: Bool = false, force: Bool = false) -> String {
        let inEnv = !(server?.envPath ?? "").isEmpty
        let platform = (server?.platform ?? "darwin").lowercased()
        let apple = platform == "darwin" || platform == "macos" || platform.contains("mac os")
        let flags = inEnv ? "" : (apple ? " --user" : " --user --break-system-packages")
        let args = pip.split(separator: " ").map { DiagServer.quote(String($0)) }.joined(separator: " ")
        let py = DiagServer.quote(server?.python ?? "python3")
        return remote("\(py) -m pip install\(upgrade ? " -U" : "")\(force ? " --force-reinstall" : "")\(flags) \(args)")
    }

    private func install(_ pkg: DepPackage, pip: String, upgrade: Bool) {
        let title = "\(upgrade ? "Updating" : "Installing") \(pkg.name)"
        guard pkg.isLocal, !upgrade else { return stream(pkg.name, title, pipCommand(pip, upgrade: upgrade)) }
        // App packages go into the backend's own interpreter; that route only knows
        // single allowlisted names, so anything else falls back to a shell pip.
        start(pkg.name, title) { run in
            await run.once { try await model.client.installAppPackage(pip: pip) }
            if run.output.contains("Unknown package") { await run.stream(model.client, pipCommand(pip)) }
        }
    }

    private func stream(_ key: String, _ title: String, _ command: String) {
        start(key, title) { run in await run.stream(model.client, command) }
    }

    private func start(_ key: String, _ title: String, _ work: @escaping (DiagCommandRun) async -> Void) {
        guard runs[key]?.running != true else { return }
        let run = DiagCommandRun(title: title)
        runs[key] = run
        Task {
            await work(run)
            if run.succeeded { await load(quiet: true) }
        }
    }
}

/// Per-backend recipe panel (web: _recipePanelHtml): model picker, pip/docker
/// variant, the commands with Copy, and Run.
private struct RecipePanel: View {
    let backend: String
    let models: [String]
    let server: DiagServer?
    let busy: Bool
    let run: (String) -> Void

    @Environment(ThemeStore.self) private var theme
    @State private var model = ""
    @State private var docker = false

    var body: some View {
        let p = theme.palette
        let recipe = DepRecipe.pick(backend, model: model)
        let hasDocker = recipe?.docker != nil
        let commands = recipe?.commands(docker: docker && hasDocker) ?? []
        let python = server.flatMap { ($0.envPath ?? "").isEmpty ? nil : $0.python }
        let runtime = docker ? commands : DepRecipe.runtime(commands, python: python)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Serving which model?").font(.ody(11)).opacity(0.75)
                Picker("Model", selection: $model) {
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                    Text("Other (generic \(backend) install)").tag("")
                }
                .labelsHidden().font(.ody(11)).frame(maxWidth: 360)
                Spacer()
                if hasDocker {
                    Picker("Variant", selection: $docker) {
                        Text("Pip").tag(false)
                        Text("Docker").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            if let recipe { Text(recipe.label).font(.ody(10, .semibold)).foregroundStyle(p.muted) }
            DiagOutputBox(text: display(runtime), maxHeight: 160, copyable: true)
            HStack {
                Spacer()
                DiagButton(title: "Run", symbol: "play.fill", prominent: true, busy: busy) {
                    run(server?.ssh(runtime.joined(separator: " && ")) ?? runtime.joined(separator: " && "))
                }
            }
        }
        .padding(10)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }

    /// The paste-ready text: pip variants start with the venv activate line.
    private func display(_ runtime: [String]) -> String {
        if docker { return runtime.joined(separator: "\n") }
        var path = server?.envPath ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        let activate = path.isEmpty ? "# (activate your venv first)"
            : "source \(path)\(path.hasSuffix("/bin/activate") ? "" : "/bin/activate")"
        return ([activate] + runtime).joined(separator: "\n")
    }
}
