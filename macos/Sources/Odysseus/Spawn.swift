import Darwin
import Foundation

enum SpawnError: Error, CustomStringConvertible {
    case failed(String, Int32)
    var description: String {
        switch self {
        case let .failed(cmd, err): "could not start \(cmd): \(String(cString: strerror(err)))"
        }
    }
}

/// Starts `argv` as the leader of a new process group (pgid == pid), so the
/// whole tree it forks can be signalled with `kill(-pid, sig)`. stdin is
/// /dev/null; stdout and stderr are appended to `log`.
func spawnProcessGroup(_ argv: [String], env: [String: String], cwd: String, log: URL) throws -> pid_t {
    var attr = posix_spawnattr_t(nil as OpaquePointer?)
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // The app ignores SIGTERM (it routes it through a normal quit); children
    // must not inherit that, or stop() could only SIGKILL them.
    var defaults = sigset_t(), empty = sigset_t()
    sigfillset(&defaults)
    sigemptyset(&empty)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setsigmask(&attr, &empty)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setpgroup(&attr, 0)

    var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    posix_spawn_file_actions_addchdir(&actions, cwd)

    let cArgs = argv.map { strdup($0) } + [nil]
    let cEnv = env.map { strdup("\($0)=\($1)") } + [nil]
    defer { (cArgs + cEnv).forEach { free($0) } }

    var pid: pid_t = 0
    let err = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
    guard err == 0 else { throw SpawnError.failed(argv[0], err) }
    return pid
}
