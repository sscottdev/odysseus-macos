import Darwin
import Foundation
import Observation

/// Where the Python backend comes from: the runtime bundled in the .app, or a
/// developer checkout (ODYSSEUS_DEV_REPO, optionally ODYSSEUS_DEV_PYTHON).
struct BackendRuntime {
    let python: String
    let appDir: String
    let bundled: Bool

    static func resolve(env: [String: String] = ProcessInfo.processInfo.environment,
                        resources: URL? = Bundle.main.resourceURL) -> BackendRuntime? {
        if let repo = env["ODYSSEUS_DEV_REPO"] {
            return BackendRuntime(python: env["ODYSSEUS_DEV_PYTHON"] ?? "\(repo)/venv/bin/python",
                                  appDir: repo, bundled: false)
        }
        guard let res = resources?.path else { return nil }
        let python = "\(res)/python/bin/python3"
        guard FileManager.default.isExecutableFile(atPath: python) else { return nil }
        return BackendRuntime(python: python, appDir: "\(res)/app", bundled: true)
    }
}

/// Owns the backend's life: starts the sidecars and the FastAPI server, waits
/// for readiness, restarts the server after a crash with backoff, and stops
/// every process group on quit.
@MainActor @Observable
final class BackendSupervisor {
    enum State: Equatable {
        case stopped, starting, ready
        case failed(String)
    }

    // Fixed by default: the web UI's localStorage is keyed to this origin. The
    // env overrides exist for running a second copy beside a dev server.
    private nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let port = env["ODYSSEUS_PORT"].flatMap(Int.init) ?? 7860
    nonisolated static let chromaPort = env["CHROMADB_PORT"].flatMap(Int.init) ?? 8100
    nonisolated static let apfelPort = 11435
    nonisolated static let baseURL = URL(string: "http://127.0.0.1:\(port)")!

    private(set) var state: State = .stopped
    let logDir = env["ODYSSEUS_LOG_DIR"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Odysseus")
    let dataDir = env["ODYSSEUS_DATA_DIR"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Odysseus")

    @ObservationIgnored private var children: [String: pid_t] = [:]
    @ObservationIgnored private var exitSources: [pid_t: DispatchSourceProcess] = [:]
    @ObservationIgnored private var crashes: [Date] = []
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var runtime: BackendRuntime?

    var ownsProcesses: Bool { !children.isEmpty }

    func start() async {
        guard state != .starting else { return }
        stopping = false
        state = .starting
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        // Another Odysseus (a dev server, a previous copy) already answers: attach to it.
        if await Self.status(Self.baseURL.appending(path: "api/health")) == 200 {
            state = .ready
            return
        }
        guard let runtime = BackendRuntime.resolve() else {
            state = .failed("No Python runtime found in the app bundle. Set ODYSSEUS_DEV_REPO to run from a checkout.")
            return
        }
        self.runtime = runtime
        if runtime.bundled {
            try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        }
        await startSidecars(runtime)
        await startServer()
    }

    /// SIGTERM every process group, give them 8 s to finish, then SIGKILL.
    func stop() async {
        stopping = true
        for pid in children.values { kill(-pid, SIGTERM) }
        let deadline = Date.now.addingTimeInterval(8)
        while !children.isEmpty, Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        for pid in children.values { kill(-pid, SIGKILL) }
        state = .stopped
    }

    // MARK: - Processes

    private func environment(_ runtime: BackendRuntime) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // Finder launches get a bare PATH; Homebrew tools (tmux, llama.cpp, apfel) live here.
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["APP_PORT"] = String(Self.port)
        env["ODYSSEUS_PARENT_PID"] = String(getpid())
        env["ODYSSEUS_LOG_DIR"] = logDir.path
        env["CHROMADB_HOST"] = "127.0.0.1"
        env["CHROMADB_PORT"] = String(Self.chromaPort)
        if runtime.bundled {
            // The bundle is signed and read-only: data, logs and caches live in ~/Library.
            env["ODYSSEUS_BUNDLED"] = "1"
            env["ODYSSEUS_DATA_DIR"] = dataDir.path
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env["PYTHONNOUSERSITE"] = "1"
        }
        return env
    }

    private func startSidecars(_ runtime: BackendRuntime) async {
        let env = environment(runtime)
        // ponytail: an orphaned sidecar from a force-quit is reused, not killed; add pid files if that misbehaves.
        if await Self.status(URL(string: "http://127.0.0.1:\(Self.chromaPort)/api/v2/heartbeat")!) == nil {
            let chromaPath = runtime.bundled ? dataDir.appending(path: "chroma").path : "\(runtime.appDir)/data/chroma"
            launch("chromadb", [runtime.python, "-c", Self.chromaLauncher,
                                "run", "--host", "127.0.0.1", "--port", String(Self.chromaPort), "--path", chromaPath],
                   env: env, cwd: runtime.appDir)
        }
        let apfel = "/opt/homebrew/bin/apfel"
        if FileManager.default.isExecutableFile(atPath: apfel),
           await Self.status(URL(string: "http://127.0.0.1:\(Self.apfelPort)/v1/models")!) == nil {
            launch("apfel", [apfel, "--serve", "--port", String(Self.apfelPort)], env: env, cwd: NSHomeDirectory())
        }
    }

    /// chromadb's CLI has no __main__; this runs it and, like the server's
    /// ODYSSEUS_PARENT_PID watchdog, exits once the app is gone (force quit).
    nonisolated static let chromaLauncher = """
        import os, signal, threading, time
        def _watch(parent=os.getppid()):
            while os.getppid() == parent:
                time.sleep(2)
            os.kill(os.getpid(), signal.SIGTERM)
        threading.Thread(target=_watch, daemon=True).start()
        from chromadb.cli.cli import app
        app()
        """

    private func startServer() async {
        guard let runtime else { return }
        state = .starting
        launch("backend", [runtime.python, "-m", "uvicorn", "app:app", "--host", "127.0.0.1",
                           "--port", String(Self.port), "--timeout-graceful-shutdown", "5"],
               env: environment(runtime), cwd: runtime.appDir)
        guard children["backend"] != nil else { return }

        // First run downloads an embedding model, so allow a few minutes.
        let deadline = Date.now.addingTimeInterval(240)
        while children["backend"] != nil, Date.now < deadline, !stopping {
            if await Self.isReady() {
                state = .ready
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if children["backend"] != nil, !stopping {
            state = .failed("The server didn't become ready in 4 minutes. See backend.log.")
        }
    }

    private func launch(_ name: String, _ argv: [String], env: [String: String], cwd: String) {
        do {
            let pid = try spawnProcessGroup(argv, env: env, cwd: cwd, log: logDir.appending(path: "\(name).log"))
            children[name] = pid
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.reap(name: name, pid: pid) }
            }
            exitSources[pid] = source
            source.resume()
        } catch {
            if name == "backend" { state = .failed(String(describing: error)) }
        }
    }

    private func reap(name: String, pid: pid_t) {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        exitSources.removeValue(forKey: pid)?.cancel()
        children.removeValue(forKey: name)
        guard name == "backend", !stopping else { return }

        crashes.append(.now)
        if Self.shouldGiveUp(crashes, now: .now) {
            state = .failed("The server crashed 5 times in 5 minutes. See backend.log.")
            return
        }
        let delay = Self.backoff(afterCrashes: crashes.count)
        state = .starting
        Task {
            try? await Task.sleep(for: delay)
            if !stopping { await startServer() }
        }
    }

    // MARK: - Policy (pure, tested)

    nonisolated static func backoff(afterCrashes n: Int) -> Duration {
        .seconds(min(60, 1 << min(max(n - 1, 0), 6)))
    }

    nonisolated static func shouldGiveUp(_ crashes: [Date], now: Date) -> Bool {
        crashes.filter { now.timeIntervalSince($0) < 300 }.count >= 5
    }

    // MARK: - HTTP probes

    /// Ready when /api/ready says so; servers that still put it behind auth (401)
    /// count as ready once /api/health answers.
    nonisolated static func isReady() async -> Bool {
        switch await status(baseURL.appending(path: "api/ready")) {
        case 200: true
        case 401: await status(baseURL.appending(path: "api/health")) == 200
        default: false
        }
    }

    /// HTTP status of a GET, or nil when nothing answers.
    nonisolated static func status(_ url: URL) async -> Int? {
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }
}
