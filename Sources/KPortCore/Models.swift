import Foundation

// MARK: - Registry (persisted in services.json)

public enum ServiceKind: String, Codable, CaseIterable, Sendable {
    /// A shell command run via `/bin/zsh -lc` inside `directory`.
    case command
    /// A docker compose project in `directory` (`docker compose up -d` / `down`).
    case compose
}

public struct ServiceConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Project/group name used for "Start all / Stop all". Empty = "Ungrouped".
    public var group: String
    public var kind: ServiceKind
    /// Absolute path. `~` is expanded at run time.
    public var directory: String
    /// Shell command for `.command`. For `.compose`, optional extra args (e.g. "-f docker-compose.dev.yml").
    public var command: String
    /// Ports this service is expected to listen on.
    public var ports: [Int]
    public var env: [String: String]

    public init(id: UUID = UUID(), name: String, group: String = "", kind: ServiceKind = .command,
                directory: String, command: String, ports: [Int] = [], env: [String: String] = [:]) {
        self.id = id; self.name = name; self.group = group; self.kind = kind
        self.directory = directory; self.command = command; self.ports = ports; self.env = env
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        kind = try c.decodeIfPresent(ServiceKind.self, forKey: .kind) ?? .command
        directory = try c.decode(String.self, forKey: .directory)
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        ports = try c.decodeIfPresent([Int].self, forKey: .ports) ?? []
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
    }

    public var expandedDirectory: String { (directory as NSString).expandingTildeInPath }
}

public struct KPortConfig: Codable, Equatable, Sendable {
    public var version: Int
    public var services: [ServiceConfig]
    public init(version: Int = 1, services: [ServiceConfig] = []) {
        self.version = version; self.services = services
    }
}

// MARK: - Runtime observations

/// One TCP socket in LISTEN state, as reported by lsof.
public struct ListeningPort: Identifiable, Hashable, Sendable {
    public var id: String { "\(pid):\(port)" }
    public var port: Int
    public var pid: Int32
    public var processName: String
    public var user: String
    /// e.g. "127.0.0.1", "*", "[::1]"
    public var address: String
    /// Full command line (`ps -o command=`), filled lazily.
    public var command: String?
    /// Working directory of the process, filled lazily.
    public var cwd: String?
    /// True for OS/system processes the UI must not offer to kill.
    public var isSystem: Bool
    /// True if the socket belongs to Docker's port forwarder (com.docker.backend, vpnkit...).
    public var isDocker: Bool

    public init(port: Int, pid: Int32, processName: String, user: String, address: String,
                command: String? = nil, cwd: String? = nil, isSystem: Bool = false, isDocker: Bool = false) {
        self.port = port; self.pid = pid; self.processName = processName; self.user = user
        self.address = address; self.command = command; self.cwd = cwd
        self.isSystem = isSystem; self.isDocker = isDocker
    }
}

public struct DockerContainer: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var image: String
    /// "running", "exited", "paused", ...
    public var state: String
    public var status: String
    /// Host-side published ports.
    public var ports: [Int]
    /// Value of label com.docker.compose.project
    public var composeProject: String?
    /// Value of label com.docker.compose.project.working_dir
    public var composeWorkingDir: String?
    public var composeService: String?

    public var isRunning: Bool { state == "running" }

    public init(id: String, name: String, image: String, state: String, status: String, ports: [Int],
                composeProject: String? = nil, composeWorkingDir: String? = nil, composeService: String? = nil) {
        self.id = id; self.name = name; self.image = image; self.state = state; self.status = status
        self.ports = ports; self.composeProject = composeProject
        self.composeWorkingDir = composeWorkingDir; self.composeService = composeService
    }
}

public enum ServiceStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(pids: [Int32])
    case stopping
    case crashed(exitCode: Int32)
}

/// A candidate service found by scanning a project folder.
public struct ServiceSuggestion: Hashable, Sendable {
    public var name: String
    public var kind: ServiceKind
    public var directory: String
    public var command: String
    public var ports: [Int]
    /// Short human explanation, e.g. "package.json script \"dev\" (vite)".
    public var source: String

    public init(name: String, kind: ServiceKind, directory: String, command: String, ports: [Int], source: String) {
        self.name = name; self.kind = kind; self.directory = directory
        self.command = command; self.ports = ports; self.source = source
    }

    public func toConfig(group: String) -> ServiceConfig {
        ServiceConfig(name: name, group: group, kind: kind, directory: directory, command: command, ports: ports)
    }
}

// MARK: - Contracts implemented by other files

public protocol PortScanning: Sendable {
    /// All TCP LISTEN sockets. Deduplicated by (pid, port). Sorted by port.
    func scan() async throws -> [ListeningPort]
    /// Fill `command` and `cwd` for a port entry.
    func enrich(_ port: ListeningPort) async -> ListeningPort
}

public protocol DockerControlling: Sendable {
    func isAvailable() async -> Bool
    func containers() async throws -> [DockerContainer]
    func start(_ containerID: String) async throws
    func stop(_ containerID: String) async throws
    func restart(_ containerID: String) async throws
    /// `docker compose <extraArgs> up -d` in directory
    func composeUp(directory: String, extraArgs: String) async throws
    /// `docker compose <extraArgs> down` in directory
    func composeDown(directory: String, extraArgs: String) async throws
    /// For a compose project discovered from labels (no registry entry).
    func composeStop(project: String) async throws
    func composeStart(project: String) async throws
}

public protocol ProjectDetecting: Sendable {
    func suggestions(in directory: URL) -> [ServiceSuggestion]
}

public enum KPortError: LocalizedError, Equatable {
    case commandFailed(command: String, status: Int32, stderr: String)
    case spawnFailed(String)
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case let .commandFailed(cmd, status, stderr):
            return "\(cmd) failed (\(status)): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        case let .spawnFailed(msg): return "Could not start: \(msg)"
        case let .refused(msg): return msg
        }
    }
}
