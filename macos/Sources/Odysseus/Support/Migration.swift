import Darwin
import Foundation

/// Import an existing Odysseus checkout into the app's data folder: every entry
/// of `<checkout>/data` (app.db with its WAL files, chroma/, uploads, the
/// `.app_key`/`.key` files BackendKeys then moves into the Keychain) plus
/// `<checkout>/.env`. Copies, never moves: the checkout keeps working.
struct MigrationPlan: Equatable {
    struct Copy: Equatable { let from: URL; let to: URL }
    let copies: [Copy]

    enum Failure: Error, CustomStringConvertible {
        case notACheckout(URL), mismatch(String)
        var description: String {
            switch self {
            case let .notACheckout(url): "\(url.path) has no data/app.db, so it isn't an Odysseus checkout that has been run."
            case let .mismatch(path): "The copy of \(path) doesn't match the original."
            }
        }
    }

    static func make(checkout: URL, dest: URL, fm: FileManager = .default) throws -> MigrationPlan {
        let data = checkout.appending(path: "data")
        guard fm.fileExists(atPath: data.appending(path: "app.db").path) else { throw Failure.notACheckout(checkout) }
        var copies = try fm.contentsOfDirectory(atPath: data.path).sorted()
            .filter { $0 != ".DS_Store" }
            .map { Copy(from: data.appending(path: $0), to: dest.appending(path: $0)) }
        let env = checkout.appending(path: ".env")
        if fm.fileExists(atPath: env.path) { copies.append(Copy(from: env, to: dest.appending(path: ".env"))) }
        return MigrationPlan(copies: copies)
    }

    /// Default folder for the picker: ~/orca/odysseus when it exists.
    static var suggestedCheckout: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: "orca/odysseus")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func execute(fm: FileManager = .default) throws {
        for copy in copies {
            try fm.createDirectory(at: copy.to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: copy.to.path) { try fm.removeItem(at: copy.to) }
            try fm.copyItem(at: copy.from, to: copy.to)
        }
        for copy in copies where Self.inventory(copy.from, fm: fm) != Self.inventory(copy.to, fm: fm) {
            throw Failure.mismatch(copy.from.path)
        }
    }

    /// Relative path → size for every regular file under `url` (or `url` itself).
    static func inventory(_ url: URL, fm: FileManager = .default) -> [String: Int] {
        func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return [:] }
        guard isDir.boolValue else { return ["": size(url)] }
        var out: [String: Int] = [:]
        let root = url.resolvingSymlinksInPath().path
        for case let file as URL in fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) ?? .init()
        where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let path = file.resolvingSymlinksInPath().path
            out[String(path.dropFirst(root.count))] = size(file)
        }
        return out
    }

    /// Processes (pid, name) holding files open in the checkout's data/ or
    /// data/chroma/: its server and Chroma. Never includes this app.
    static func processesUsing(checkout: URL) -> [(pid: pid_t, name: String)] {
        let data = checkout.appending(path: "data")
        let lsof = Process()
        lsof.executableURL = URL(filePath: "/usr/sbin/lsof")
        lsof.arguments = ["-F", "pc", "+d", data.path, "+d", data.appending(path: "chroma").path]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return [] }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        lsof.waitUntilExit()
        return parseLsof(out).filter { $0.pid != getpid() }
    }

    /// `lsof -F pc` output: "p<pid>" then "c<command>" lines per process.
    static func parseLsof(_ out: String) -> [(pid: pid_t, name: String)] {
        var result: [(pid: pid_t, name: String)] = []
        for line in out.split(separator: "\n") {
            if line.hasPrefix("p"), let pid = pid_t(line.dropFirst()) {
                result.append((pid, ""))
            } else if line.hasPrefix("c"), !result.isEmpty {
                result[result.count - 1].name = String(line.dropFirst())
            }
        }
        return result
    }

    /// SIGTERM, wait up to 10 s, then SIGKILL whatever is left.
    static func stop(_ pids: [pid_t]) async {
        for pid in pids { kill(pid, SIGTERM) }
        for _ in 0..<100 where pids.contains(where: { kill($0, 0) == 0 }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
}
