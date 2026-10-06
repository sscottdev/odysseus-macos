import Foundation
import Testing
@testable import Odysseus

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "ody-support-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func fernetKeysMatchPythonFormat() {
    let key = BackendKeys.newFernetKey()
    #expect(key.count == 44 && key.hasSuffix("="))
    #expect(!key.contains("+") && !key.contains("/"))
    #expect(BackendKeys.isFernetKey(key))
    #expect(BackendKeys.isFernetKey("ZmDfcTF7_60GrrY167zsiPd67pEvs0aGOv2oasOM1Pg="))  // Fernet.generate_key()
    #expect(!BackendKeys.isFernetKey("not-a-key"))
    #expect(BackendKeys.newFernetKey() != key)
}

@Test func keyFileInDataDirWinsAndMovesIntoKeychain() throws {
    let dir = try tempDir()
    let keychain = Keychain(service: "com.odysseus.tests.\(UUID())")
    defer { BackendKeys.files.keys.forEach(keychain.delete); try? FileManager.default.removeItem(at: dir) }

    let imported = BackendKeys.newFernetKey()
    try (imported + "\n").write(to: dir.appending(path: ".app_key"), atomically: true, encoding: .utf8)
    let first = try BackendKeys.environment(dataDir: dir, keychain: keychain)
    #expect(first["ODYSSEUS_APP_KEY"] == imported)
    #expect(BackendKeys.isFernetKey(first["ODYSSEUS_API_KEY_KEY"] ?? ""))
    #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ".app_key").path))

    #expect(try BackendKeys.environment(dataDir: dir, keychain: keychain) == first)
}

@Test func logRotationKeepsThree() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appending(path: "backend.log")
    for round in 1...5 {
        try String(repeating: "\(round)", count: 20).write(to: log, atomically: true, encoding: .utf8)
        rotateLog(log, maxBytes: 10)
    }
    try "small".write(to: log, atomically: true, encoding: .utf8)
    rotateLog(log, maxBytes: 10)
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    #expect(names == ["backend.log", "backend.log.1", "backend.log.2", "backend.log.3"])
    #expect(try String(contentsOf: URL(filePath: log.path + ".1"), encoding: .utf8).hasPrefix("5"))
    #expect(try String(contentsOf: URL(filePath: log.path + ".3"), encoding: .utf8).hasPrefix("3"))
}

@Test func pidMatchingNeedsOrphanAndSameArgv() {
    let argv = ["/py", "-m", "uvicorn", "app:app"]
    #expect(PidFile.isStale(recorded: argv, running: argv, parent: 1))
    #expect(!PidFile.isStale(recorded: argv, running: argv, parent: 4242))      // another copy's live child
    #expect(!PidFile.isStale(recorded: argv, running: ["/bin/zsh"], parent: 1)) // recycled pid
    #expect(!PidFile.isStale(recorded: argv, running: nil, parent: nil))        // gone
    #expect(PidFile.isStale(recorded: argv, running: ["/Python.app/Python"] + argv.dropFirst(), parent: 1))
}

@Test func staleOrphanIsKilledButLiveChildIsNot() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appending(path: "orphan.pid")
    // sh backgrounds a sleep and exits, so the sleep is reparented to launchd.
    let sh = try spawnProcessGroup(["/bin/sh", "-c", "/bin/sleep 30 & echo $! > '\(out.path)'"],
                                   env: [:], cwd: "/", log: dir.appending(path: "sh.log"))
    var status: Int32 = 0
    waitpid(sh, &status, 0)
    let orphan = try #require(pid_t(String(contentsOf: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    defer { kill(orphan, SIGKILL) }
    for _ in 0..<50 where processArguments(orphan) != ["/bin/sleep", "30"] { usleep(20_000) }  // exec race
    #expect(processArguments(orphan) == ["/bin/sleep", "30"])
    #expect(parentPID(orphan) == 1)

    let live = try spawnProcessGroup(["/bin/sleep", "30"], env: [:], cwd: "/", log: dir.appending(path: "live.log"))
    defer { kill(-live, SIGKILL); waitpid(live, &status, 0) }

    PidFile(url: dir.appending(path: "a.pid")).write(pid: live, argv: ["/bin/sleep", "30"])
    PidFile(url: dir.appending(path: "a.pid")).killIfStale()
    #expect(kill(live, 0) == 0)

    let file = PidFile(url: dir.appending(path: "b.pid"))
    file.write(pid: orphan, argv: ["/bin/sleep", "30"])
    let started = Date.now
    file.killIfStale()
    for _ in 0..<50 where kill(orphan, 0) == 0 { usleep(20_000) }  // launchd reaps it
    #expect(kill(orphan, 0) != 0)
    #expect(Date.now.timeIntervalSince(started) < 2)  // SIGTERM worked, no SIGKILL fallback
    #expect(!FileManager.default.fileExists(atPath: file.url.path))
}

@Test func migrationCopiesDataAndEnvAndVerifies() throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let checkout = root.appending(path: "odysseus"), dest = root.appending(path: "AppSupport")
    let data = checkout.appending(path: "data")
    try FileManager.default.createDirectory(at: data.appending(path: "chroma/seg"), withIntermediateDirectories: true)
    for (path, body) in [("app.db", "db"), ("app.db-wal", "wal"), (".app_key", "k"), ("chroma/seg/x.bin", "vec")] {
        try body.write(to: data.appending(path: path), atomically: true, encoding: .utf8)
    }
    try "OPENAI_API_KEY=x".write(to: checkout.appending(path: ".env"), atomically: true, encoding: .utf8)

    let plan = try MigrationPlan.make(checkout: checkout, dest: dest)
    #expect(plan.copies.map(\.to.lastPathComponent) == [".app_key", "app.db", "app.db-wal", "chroma", ".env"])
    try plan.execute()
    #expect(MigrationPlan.inventory(data) == MigrationPlan.inventory(dest.appending(path: "chroma")).reduce(into: [
        "/app.db": 2, "/app.db-wal": 3, "/.app_key": 1]) { $0["/chroma" + $1.key] = $1.value })
    #expect(FileManager.default.fileExists(atPath: dest.appending(path: ".env").path))
    #expect(FileManager.default.fileExists(atPath: data.appending(path: "app.db").path))  // copied, not moved

    #expect(throws: MigrationPlan.Failure.self) { try MigrationPlan.make(checkout: root, dest: dest) }
}

@Test func lsofOutputParses() {
    let parsed = MigrationPlan.parseLsof("p123\ncpython3.11\np456\ncchroma\n")
    #expect(parsed.map(\.pid) == [123, 456])
    #expect(parsed.map(\.name) == ["python3.11", "chroma"])
}
