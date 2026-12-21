import Darwin
import Foundation

/// A process started by KPORT for a `.command` service.
public final class ManagedProcess: @unchecked Sendable {
    public let serviceID: UUID
    public let pid: pid_t
    public let startedAt = Date()
    public let log: LogBuffer
    private let lock = NSLock()
    private var _exitCode: Int32?
    private var _stopRequested = false
    /// Keeps the read end of the output pipe alive for the life of the process.
    var outputHandle: FileHandle?

    init(serviceID: UUID, pid: pid_t, log: LogBuffer) {
        self.serviceID = serviceID; self.pid = pid; self.log = log
    }

    /// nil while the shell process is alive.
    public var exitCode: Int32? { lock.lock(); defer { lock.unlock() }; return _exitCode }
    public var isAlive: Bool { exitCode == nil }
    /// True once the user asked to stop it (so the exit is not a crash).
    public var stopRequested: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _stopRequested }
        set { lock.lock(); _stopRequested = newValue; lock.unlock() }
    }

    func markExited(_ code: Int32) { lock.lock(); _exitCode = code; lock.unlock() }
}

public struct ProcessInfoEntry: Sendable, Hashable {
    public var pid: pid_t
    public var ppid: pid_t
    public var pgid: pid_t
    public var uid: uid_t
}

/// Spawns services in their own process group and stops whole process trees safely.
public final class ProcessController: @unchecked Sendable {
    public typealias ExitHandler = @Sendable (_ process: ManagedProcess, _ exitCode: Int32) -> Void

    private let lock = NSLock()
    private var processes: [UUID: ManagedProcess] = [:]
    /// Called on a background thread when a managed shell process exits.
    public var onExit: ExitHandler?
    public var gracePeriod: TimeInterval = 3

    public init() {}

    public func managed(_ serviceID: UUID) -> ManagedProcess? {
        lock.lock(); defer { lock.unlock() }
        return processes[serviceID]
    }

    /// Log buffer for a service, kept across restarts until the service is started again.
    public func log(for serviceID: UUID) -> LogBuffer? { managed(serviceID)?.log }

    // MARK: Start

    /// Starts `service.command` via `/bin/zsh -lc` in `service.directory`, in a new process group.
    @discardableResult
    public func start(_ service: ServiceConfig) throws -> ManagedProcess {
        guard service.kind == .command else { throw KPortError.refused("Not a command service") }
        if let existing = managed(service.id), existing.isAlive {
            throw KPortError.refused("\(service.name) is already running (pid \(existing.pid))")
        }
        let dir = service.expandedDirectory
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
            throw KPortError.spawnFailed("folder not found: \(dir)")
        }
        let trimmed = service.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KPortError.spawnFailed("empty command") }

        let script = "cd -- \(Self.shellQuote(dir)) && \(trimmed)"
        let argv = ["/bin/zsh", "-lc", script]

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Shell.searchPath + ":" + (env["PATH"] ?? "")
        env["FORCE_COLOR"] = "0"
        env["KPORT_SERVICE"] = service.name
        for (k, v) in service.env { env[k] = v }
        let envp = env.map { "\($0.key)=\($0.value)" }

        let pipe = Pipe()
        let readFD = pipe.fileHandleForReading.fileDescriptor
        let writeFD = pipe.fileHandleForWriting.fileDescriptor

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, 1)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, 2)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_addclose(&fileActions, writeFD)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // New process group (pgid == child pid) so we can signal the whole tree.
        posix_spawnattr_setpgroup(&attr, 0)
        // Reset signal mask/defaults so the child is killable normally.
        var emptySet = sigset_t()
        sigemptyset(&emptySet)
        posix_spawnattr_setsigmask(&attr, &emptySet)
        var defaultSet = sigset_t()
        sigfillset(&defaultSet)
        posix_spawnattr_setsigdefault(&attr, &defaultSet)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK
                                              | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var pid: pid_t = 0
        let rc = Self.withCStrings(argv) { cArgv in
            Self.withCStrings(envp) { cEnv in
                posix_spawn(&pid, argv[0], &fileActions, &attr, cArgv, cEnv)
            }
        }
        try? pipe.fileHandleForWriting.close()
        guard rc == 0 else {
            try? pipe.fileHandleForReading.close()
            throw KPortError.spawnFailed(String(cString: strerror(rc)))
        }

        let log = LogBuffer()
        log.appendLine("▶︎ \(trimmed)   (pid \(pid), \(dir))")
        let proc = ManagedProcess(serviceID: service.id, pid: pid, log: log)
        lock.lock(); processes[service.id] = proc; lock.unlock()

        let reader = pipe.fileHandleForReading
        proc.outputHandle = reader
        reader.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { log.append(data) }
        }

        let thread = Thread { [weak self] in
            var status: Int32 = 0
            var r: pid_t
            repeat { r = waitpid(pid, &status, 0) } while r == -1 && errno == EINTR
            let code = Self.decodeWaitStatus(status)
            proc.markExited(code)
            log.appendLine("■ exited with code \(code)")
            self?.onExit?(proc, code)
        }
        thread.name = "kport.wait.\(pid)"
        thread.start()
        return proc
    }

    // MARK: Stop

    /// Stops a managed service: SIGTERM to its process group and descendants, SIGKILL after the grace period.
    public func stop(_ serviceID: UUID) async {
        guard let proc = managed(serviceID), proc.isAlive else { return }
        proc.stopRequested = true
        proc.log.appendLine("■ stopping…")
        _ = await Self.terminateTree(rootPID: proc.pid, grace: gracePeriod, includeGroup: true)
    }

    /// Stops every managed process (used on app quit).
    public func stopAll() async {
        let ids: [UUID] = { lock.lock(); defer { lock.unlock() }; return Array(processes.keys) }()
        await withTaskGroup(of: Void.self) { g in
            for id in ids { g.addTask { await self.stop(id) } }
        }
    }

    // MARK: Process tree utilities

    /// Snapshot of all processes (pid, ppid, pgid, uid).
    public static func processTable() -> [ProcessInfoEntry] {
        guard let r = try? Shell.runSync("/bin/ps", ["-axo", "pid=,ppid=,pgid=,uid="], timeout: 5) else { return [] }
        return parseProcessTable(r.stdout)
    }

    public static func parseProcessTable(_ text: String) -> [ProcessInfoEntry] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 4, let pid = pid_t(f[0]), let ppid = pid_t(f[1]),
                  let pgid = pid_t(f[2]), let uid = uid_t(f[3]) else { return nil }
            return ProcessInfoEntry(pid: pid, ppid: ppid, pgid: pgid, uid: uid)
        }
    }

    /// `root` plus all descendants; when `includeGroup` and root leads its own group, also every group member.
    public static func treePIDs(root: pid_t, table: [ProcessInfoEntry], includeGroup: Bool) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for e in table { children[e.ppid, default: []].append(e.pid) }
        var result: [pid_t] = []
        var seen = Set<pid_t>()
        var stack = [root]
        while let p = stack.popLast() {
            guard seen.insert(p).inserted else { continue }
            result.append(p)
            stack.append(contentsOf: children[p] ?? [])
        }
        if includeGroup {
            for e in table where e.pgid == root && !seen.contains(e.pid) {
                seen.insert(e.pid); result.append(e.pid)
            }
        }
        return result
    }

    /// Why a pid must not be killed, or nil if it is safe.
    public static func refusalReason(pid: pid_t, allowOtherUsers: Bool = false) -> String? {
        if pid <= 1 { return "Refusing to kill pid \(pid)" }
        if pid == getpid() { return "Refusing to kill KPORT itself" }
        let table = processTable()
        if let e = table.first(where: { $0.pid == pid }), e.uid != getuid(), !allowOtherUsers {
            return "pid \(pid) belongs to another user"
        }
        return nil
    }

    /// Sends SIGTERM to `rootPID` and its descendants (and process group), waits up to `grace`
    /// seconds, then SIGKILLs survivors. Returns true when everything is gone.
    /// Callers are responsible for safety checks (`refusalReason`) on arbitrary pids.
    @discardableResult
    public static func terminateTree(rootPID: pid_t, grace: TimeInterval = 3, includeGroup: Bool = true) async -> Bool {
        guard rootPID > 1, rootPID != getpid() else { return false }
        let me = getpid()
        let targets = treePIDs(root: rootPID, table: processTable(), includeGroup: includeGroup)
            .filter { $0 > 1 && $0 != me }
        // Signal the group first (catches children we may have missed), then each pid.
        if includeGroup, getpgid(rootPID) == rootPID { killpg(rootPID, SIGTERM) }
        for p in targets.reversed() { kill(p, SIGTERM) }

        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline {
            if targets.allSatisfy({ !isAlive($0) }) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if includeGroup, getpgid(rootPID) == rootPID { killpg(rootPID, SIGKILL) }
        for p in targets where isAlive(p) { kill(p, SIGKILL) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        return targets.allSatisfy { !isAlive($0) }
    }

    /// True if the pid exists and is not a zombie we can no longer signal.
    public static func isAlive(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    // MARK: Helpers

    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func decodeWaitStatus(_ status: Int32) -> Int32 {
        let sig = status & 0x7f
        if sig == 0 { return (status >> 8) & 0xff }
        return 128 + sig
    }

    private static func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
        var ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        ptrs.append(nil)
        defer { for p in ptrs { free(p) } }
        return body(ptrs)
    }
}
