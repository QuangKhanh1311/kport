import Foundation
import KPortCore
import SwiftUI

/// Something the user must confirm before KPORT kills a process.
struct KillConfirmation: Identifiable {
    enum Action {
        /// Kill these listeners, then start the service.
        case killThenStart(ServiceConfig)
        /// Kill one unmanaged listener.
        case killPort
    }
    let id = UUID()
    let action: Action
    let victims: [ListeningPort]

    var title: String {
        switch action {
        case let .killThenStart(s):
            return "Port in use — kill and start \(s.name)?"
        case .killPort:
            return "Kill \(victims.first?.processName ?? "process")?"
        }
    }

    var message: String {
        victims.map { "\($0.processName) (pid \($0.pid)) on :\($0.port)" + ($0.cwd.map { "\n\($0)" } ?? "") }
            .joined(separator: "\n")
    }
}

/// Display state for one registry service.
struct ServiceRow: Identifiable {
    let service: ServiceConfig
    let status: ServiceStatus
    /// Ports of this service that are currently listening.
    let livePorts: [Int]
    var id: UUID { service.id }
}

struct ServiceGroup: Identifiable {
    let name: String
    let rows: [ServiceRow]
    var id: String { name }
    var runningCount: Int { rows.filter { if case .running = $0.status { return true } else { return false } }.count }
}

@MainActor
final class AppModel: ObservableObject {
    // Dependencies
    let store: ConfigStore
    let scanner = PortScanner()
    let docker = DockerClient()
    let detector = ProjectDetector()
    let processes = ProcessController()
    var notify: (_ title: String, _ body: String) -> Void = { _, _ in }

    // State
    @Published private(set) var services: [ServiceConfig] = []
    @Published private(set) var ports: [ListeningPort] = []
    @Published private(set) var containers: [DockerContainer] = []
    @Published private(set) var dockerAvailable = false
    @Published private(set) var busy: Set<String> = []   // service ids / container ids / "pid:port" in flight
    @Published var showAllPorts = false { didSet { Task { await refresh() } } }
    @Published var menuOpen = false { didSet { if menuOpen { Task { await refresh() } } } }
    @Published var pendingKill: KillConfirmation?
    @Published var lastError: String?
    /// Exit codes of managed processes that died without a user stop.
    @Published private(set) var crashed: [UUID: Int32] = [:]

    private var pollTask: Task<Void, Never>?
    private var enrichCache: [Int32: (command: String?, cwd: String?)] = [:]
    private var lastDockerCheck = Date.distantPast
    private let currentUser = NSUserName()

    init(store: ConfigStore = ConfigStore()) {
        self.store = store
        do { services = try store.load().services } catch { lastError = "services.json: \(error.localizedDescription)" }
        store.onChange = { [weak self] cfg in Task { @MainActor in self?.services = cfg.services } }
        store.onError = { [weak self] err in
            Task { @MainActor in self?.lastError = "services.json: \(err.localizedDescription)" }
        }
        store.startWatching()
        processes.onExit = { [weak self] proc, code in
            Task { @MainActor in self?.handleExit(proc, code: code) }
        }
        startPolling()
    }

    // MARK: Polling

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let interval: UInt64 = (self?.menuOpen ?? false) ? 2 : 10
                try? await Task.sleep(nanoseconds: interval * 1_000_000_000)
            }
        }
    }

    func refresh() async {
        var scanned = (try? await scanner.scan()) ?? []
        // Enrich only processes we have not seen (pids are cached).
        let unknown = scanned.filter { enrichCache[$0.pid] == nil }
        if !unknown.isEmpty {
            for p in await scanner.enrich(unknown) { enrichCache[p.pid] = (p.command, p.cwd) }
        }
        let livePIDs = Set(scanned.map(\.pid))
        enrichCache = enrichCache.filter { livePIDs.contains($0.key) }
        for i in scanned.indices {
            if let e = enrichCache[scanned[i].pid] { scanned[i].command = e.command; scanned[i].cwd = e.cwd }
        }
        ports = scanned

        // Docker: re-check availability every 10 s when down; list containers every refresh when up.
        if dockerAvailable || Date().timeIntervalSince(lastDockerCheck) > 10 {
            lastDockerCheck = Date()
            if let list = try? await docker.containers() {
                containers = list; dockerAvailable = true
            } else {
                dockerAvailable = await docker.isAvailable()
                if !dockerAvailable { containers = [] }
            }
        }
    }

    // MARK: Derived state

    var groups: [ServiceGroup] {
        var order: [String] = []
        var byGroup: [String: [ServiceRow]] = [:]
        for s in services {
            let g = s.group.isEmpty ? "Ungrouped" : s.group
            if byGroup[g] == nil { order.append(g) }
            byGroup[g, default: []].append(row(for: s))
        }
        return order.map { ServiceGroup(name: $0, rows: byGroup[$0] ?? []) }
    }

    func row(for s: ServiceConfig) -> ServiceRow {
        let live = Set(ports.map(\.port))
        let livePorts = s.ports.filter { live.contains($0) }
        return ServiceRow(service: s, status: status(for: s), livePorts: livePorts)
    }

    func status(for s: ServiceConfig) -> ServiceStatus {
        if busy.contains(s.id.uuidString) {
            return isUp(s) ? .stopping : .starting
        }
        switch s.kind {
        case .command:
            let listeners = ports.filter { s.ports.contains($0.port) }
            if !listeners.isEmpty { return .running(pids: Array(Set(listeners.map(\.pid))).sorted()) }
            if let proc = processes.managed(s.id), proc.isAlive {
                // Alive but no port yet; with no declared ports treat as running.
                return s.ports.isEmpty ? .running(pids: [proc.pid]) : .starting
            }
            if let code = crashed[s.id] { return .crashed(exitCode: code) }
            return .stopped
        case .compose:
            let mine = composeContainers(for: s)
            return mine.contains(where: \.isRunning) ? .running(pids: []) : .stopped
        }
    }

    private func isUp(_ s: ServiceConfig) -> Bool {
        switch s.kind {
        case .command:
            return ports.contains { s.ports.contains($0.port) } || (processes.managed(s.id)?.isAlive ?? false)
        case .compose:
            return composeContainers(for: s).contains(where: \.isRunning)
        }
    }

    func composeContainers(for s: ServiceConfig) -> [DockerContainer] {
        let dir = Self.canonical(s.expandedDirectory)
        return containers.filter { c in c.composeWorkingDir.map { Self.canonical($0) == dir } ?? false }
    }

    /// Listening ports not owned by a registry service and not Docker forwarders.
    var unmanagedPorts: [ListeningPort] {
        let claimed = Set(services.filter { $0.kind == .command }.flatMap(\.ports))
        let composeClaimed = Set(services.filter { $0.kind == .compose }.flatMap { composeContainers(for: $0).flatMap(\.ports) })
        let dockerPorts = Set(containers.filter(\.isRunning).flatMap(\.ports))
        return ports.filter { p in
            if claimed.contains(p.port) || composeClaimed.contains(p.port) { return false }
            if p.isDocker && dockerPorts.contains(p.port) { return false } // shown in Docker section
            if showAllPorts { return true }
            return p.user == currentUser && !p.isSystem && !Self.isAppHelper(p)
        }
    }

    /// Docker containers not covered by a registry compose service, grouped by compose project.
    var dockerGroups: [(project: String?, containers: [DockerContainer])] {
        let registryDirs = Set(services.filter { $0.kind == .compose }.map { Self.canonical($0.expandedDirectory) })
        let rest = containers.filter { c in
            guard let wd = c.composeWorkingDir else { return true }
            return !registryDirs.contains(Self.canonical(wd))
        }
        return DockerClient.group(rest)
    }

    func log(for s: ServiceConfig) -> LogBuffer? { processes.log(for: s.id) }

    // MARK: Service actions

    func start(_ s: ServiceConfig) {
        switch s.kind {
        case .command:
            let conflicts = ports.filter { s.ports.contains($0.port) }
            if !conflicts.isEmpty {
                // Something already listens on our port (maybe the service itself, started outside KPORT).
                pendingKill = KillConfirmation(action: .killThenStart(s), victims: conflicts)
                return
            }
            launch(s)
        case .compose:
            perform(s.id.uuidString) { [docker] in
                try await docker.composeUp(directory: s.expandedDirectory, extraArgs: s.command)
            }
        }
    }

    private func launch(_ s: ServiceConfig) {
        crashed[s.id] = nil
        do { try processes.start(s) } catch { lastError = "\(s.name): \(error.localizedDescription)" }
        Task { await refresh() }
    }

    func stop(_ s: ServiceConfig) {
        switch s.kind {
        case .command:
            crashed[s.id] = nil
            let managedAlive = processes.managed(s.id)?.isAlive ?? false
            let listeners = ports.filter { s.ports.contains($0.port) }
            perform(s.id.uuidString) { [processes] in
                if managedAlive { await processes.stop(s.id) }
                // Also stop listeners on the service's ports that KPORT did not start
                // (e.g. started in a terminal). Only safe, own-user processes.
                for p in listeners where !p.isSystem && !p.isDocker {
                    if ProcessController.refusalReason(pid: p.pid) == nil {
                        await ProcessController.terminateTree(rootPID: p.pid, includeGroup: false)
                    }
                }
            }
        case .compose:
            perform(s.id.uuidString) { [docker] in
                try await docker.composeDown(directory: s.expandedDirectory, extraArgs: s.command)
            }
        }
    }

    func restart(_ s: ServiceConfig) {
        Task {
            stop(s)
            while busy.contains(s.id.uuidString) { try? await Task.sleep(nanoseconds: 100_000_000) }
            await refresh()
            start(s)
        }
    }

    func startGroup(_ g: ServiceGroup) {
        // Compose (databases) first, then the rest.
        let sorted = g.rows.map(\.service).sorted { a, b in a.kind == .compose && b.kind != .compose }
        for s in sorted where !isUp(s) { start(s) }
    }

    func stopGroup(_ g: ServiceGroup) {
        for r in g.rows where isUp(r.service) { stop(r.service) }
    }

    // MARK: Port actions

    /// Asks for confirmation before killing an unmanaged listener.
    func requestKill(_ p: ListeningPort) {
        if let reason = refusal(for: p) { lastError = reason; return }
        pendingKill = KillConfirmation(action: .killPort, victims: [p])
    }

    func canKill(_ p: ListeningPort) -> Bool { refusal(for: p) == nil }

    private func refusal(for p: ListeningPort) -> String? {
        if p.isDocker { return "\(p.processName) is Docker's port forwarder — stop the container instead." }
        if p.isSystem { return "\(p.processName) is a system process." }
        if p.user != currentUser && !showAllPorts { return "\(p.processName) belongs to \(p.user)." }
        return nil
    }

    func confirmKill() {
        guard let c = pendingKill else { return }
        pendingKill = nil
        let victims = c.victims.filter { refusal(for: $0) == nil }
        let blocked = c.victims.filter { refusal(for: $0) != nil }
        if !blocked.isEmpty {
            lastError = blocked.compactMap { refusal(for: $0) }.joined(separator: "\n")
            return
        }
        let key = victims.map(\.id).joined(separator: ",")
        busy.insert(key)
        Task {
            for v in victims {
                if let reason = ProcessController.refusalReason(pid: v.pid, allowOtherUsers: showAllPorts) {
                    lastError = reason; continue
                }
                let ok = await ProcessController.terminateTree(rootPID: v.pid, includeGroup: false)
                if !ok { lastError = "Could not kill pid \(v.pid)" }
            }
            busy.remove(key)
            await refresh()
            if case let .killThenStart(s) = c.action {
                if ports.contains(where: { s.ports.contains($0.port) }) {
                    lastError = "Port still busy — not starting \(s.name)"
                } else {
                    launch(s)
                }
            }
        }
    }

    func cancelKill() { pendingKill = nil }

    /// Draft service built from a running port, for the edit sheet.
    func adoptDraft(_ p: ListeningPort) -> ServiceConfig {
        let dir = p.cwd ?? NSHomeDirectory()
        let name = (dir as NSString).lastPathComponent
        return ServiceConfig(name: name.isEmpty ? p.processName : name,
                             group: "", kind: .command, directory: dir,
                             command: p.command ?? "", ports: [p.port])
    }

    // MARK: Docker actions

    func dockerStart(_ c: DockerContainer) { perform(c.id) { [docker] in try await docker.start(c.id) } }
    func dockerStop(_ c: DockerContainer) { perform(c.id) { [docker] in try await docker.stop(c.id) } }
    func dockerRestart(_ c: DockerContainer) { perform(c.id) { [docker] in try await docker.restart(c.id) } }
    func composeProjectStart(_ project: String) { perform(project) { [docker] in try await docker.composeStart(project: project) } }
    func composeProjectStop(_ project: String) { perform(project) { [docker] in try await docker.composeStop(project: project) } }

    // MARK: Registry

    func save(_ s: ServiceConfig) {
        do { try store.upsert(s); services = store.config.services } catch { lastError = error.localizedDescription }
    }

    func delete(_ s: ServiceConfig) {
        Task {
            if processes.managed(s.id)?.isAlive ?? false { await processes.stop(s.id) }
            do { try store.remove(id: s.id); services = store.config.services } catch { lastError = error.localizedDescription }
        }
    }

    func suggestions(in folder: URL) -> [ServiceSuggestion] { detector.suggestions(in: folder) }

    var knownGroups: [String] { store.groups() }

    // MARK: Lifecycle

    /// Stops services KPORT started (called on quit).
    func shutdown() async { await processes.stopAll() }

    private func handleExit(_ proc: ManagedProcess, code: Int32) {
        guard !proc.stopRequested else { return }
        guard let s = services.first(where: { $0.id == proc.serviceID }) else { return }
        if code != 0 {
            crashed[s.id] = code
            notify("\(s.name) crashed", "Exited with code \(code). Open KPORT to see the log.")
        } else if !s.ports.isEmpty, !ports.contains(where: { s.ports.contains($0.port) }) {
            // Shell exited 0 and nothing listens: the service ended (or daemonized elsewhere).
            notify("\(s.name) stopped", "The process exited.")
        }
        Task { await refresh() }
    }

    private func perform(_ key: String, _ op: @escaping @Sendable () async throws -> Void) {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        Task {
            do { try await op() } catch { lastError = error.localizedDescription }
            busy.remove(key)
            await refresh()
        }
    }

    /// GUI app helpers (IDEs, chat apps, Electron) listening on ports — noise for a dev-port view.
    static func isAppHelper(_ p: ListeningPort) -> Bool {
        guard let cmd = p.command else { return false }
        return cmd.contains(".app/Contents/")
    }

    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
