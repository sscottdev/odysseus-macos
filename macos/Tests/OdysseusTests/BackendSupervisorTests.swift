import Foundation
import Testing
@testable import Odysseus

@Test func backoffDoublesAndCapsAtOneMinute() {
    #expect(BackendSupervisor.backoff(afterCrashes: 1) == .seconds(1))
    #expect(BackendSupervisor.backoff(afterCrashes: 2) == .seconds(2))
    #expect(BackendSupervisor.backoff(afterCrashes: 4) == .seconds(8))
    #expect(BackendSupervisor.backoff(afterCrashes: 7) == .seconds(60))
    #expect(BackendSupervisor.backoff(afterCrashes: 40) == .seconds(60))
}

@Test func givesUpAfterFiveCrashesInFiveMinutes() {
    let now = Date.now
    let recent = (0..<5).map { now.addingTimeInterval(Double(-$0 * 30)) }
    #expect(BackendSupervisor.shouldGiveUp(recent, now: now))
    #expect(!BackendSupervisor.shouldGiveUp(Array(recent.prefix(4)), now: now))
    let old = (0..<5).map { now.addingTimeInterval(Double(-400 - $0)) }
    #expect(!BackendSupervisor.shouldGiveUp(old, now: now))
}

@Test func runtimePrefersDevCheckout() {
    let dev = BackendRuntime.resolve(env: ["ODYSSEUS_DEV_REPO": "/src/odysseus"], resources: nil)
    #expect(dev?.python == "/src/odysseus/venv/bin/python")
    #expect(dev?.bundled == false)
    #expect(BackendRuntime.resolve(env: [:], resources: URL(filePath: "/nonexistent")) == nil)
}

@Test func spawnedProcessLeadsItsOwnGroup() throws {
    let log = FileManager.default.temporaryDirectory.appending(path: "spawn-test-\(UUID()).log")
    let pid = try spawnProcessGroup(["/bin/sh", "-c", "echo hi; sleep 5"], env: [:], cwd: "/", log: log)
    defer { kill(-pid, SIGKILL); var s: Int32 = 0; waitpid(pid, &s, 0) }
    #expect(getpgid(pid) == pid)
}
