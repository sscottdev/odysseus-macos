import Darwin
import Foundation

/// Size-based rotation: `log` → `log.1` → … → `log.<keep>`, oldest dropped.
/// ponytail: runs when a process is (re)spawned, not while it writes; a
/// server that runs for weeks can outgrow the cap until its next restart.
func rotateLog(_ log: URL, maxBytes: Int = 10 << 20, keep: Int = 3) {
    let fm = FileManager.default
    guard let size = (try? fm.attributesOfItem(atPath: log.path))?[.size] as? Int, size > maxBytes else { return }
    let rotated = { (n: Int) in URL(filePath: log.path + ".\(n)") }
    try? fm.removeItem(at: rotated(keep))
    for n in stride(from: keep - 1, through: 1, by: -1) {
        try? fm.moveItem(at: rotated(n), to: rotated(n + 1))
    }
    try? fm.moveItem(at: log, to: rotated(1))
}

/// A launched child recorded in `run/<name>.pid` as JSON {pid, argv}. On the
/// next launch it is killed only if that pid is now an orphan (reparented to
/// launchd) running the same arguments, so a recycled pid or another copy's
/// live child is never touched.
struct PidFile {
    struct Record: Codable { let pid: pid_t; let argv: [String] }
    let url: URL

    func write(pid: pid_t, argv: [String]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Record(pid: pid, argv: argv)).write(to: url, options: .atomic)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func read() -> Record? {
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Record.self, from: data), record.pid > 1 else { return nil }
        return record
    }

    /// argv[0] is skipped: a framework Python re-execs itself as Python.app.
    nonisolated static func isStale(recorded: [String], running: [String]?, parent: pid_t?) -> Bool {
        guard parent == 1, let running, !recorded.isEmpty else { return false }
        return running.dropFirst() == recorded.dropFirst()
    }

    /// Kill the recorded process group if it's our orphan, then forget it.
    /// Records of this app's own live children (a Retry) are kept.
    func killIfStale() {
        guard let r = read() else { return remove() }
        let parent = parentPID(r.pid)
        if parent == getpid() { return }
        defer { remove() }
        guard Self.isStale(recorded: r.argv, running: processArguments(r.pid), parent: parent) else { return }
        let pid = r.pid
        kill(-pid, SIGTERM); kill(pid, SIGTERM)
        for _ in 0..<30 where kill(pid, 0) == 0 { usleep(100_000) }
        kill(-pid, SIGKILL); kill(pid, SIGKILL)
    }
}

/// argv of a running process (KERN_PROCARGS2), or nil.
func processArguments(_ pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
    let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
    // Layout: argc, exec path, NUL padding, then argc NUL-terminated args.
    var fields = buf[4..<size].split(separator: 0, omittingEmptySubsequences: true).dropFirst()
    fields = fields.prefix(Int(argc))
    return fields.map { String(decoding: $0, as: UTF8.self) }
}

func parentPID(_ pid: pid_t) -> pid_t? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
}
