import Foundation

public struct PortScanner: PortScanning {
    public init() {}

    public func scan() async throws -> [ListeningPort] {
        let arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-FpcLn"]
        let result = try await Shell.run("/usr/sbin/lsof", arguments)
        // lsof reports no matching sockets with exit status 1.
        if result.status == 1 { return [] }
        guard result.status == 0 else {
            throw KPortError.commandFailed(command: "/usr/sbin/lsof " + arguments.joined(separator: " "),
                                          status: result.status, stderr: result.stderr)
        }
        return Self.parseLsof(result.stdout)
    }

    public func enrich(_ port: ListeningPort) async -> ListeningPort {
        guard port.pid > 0 else { return port }
        let pid = String(port.pid)
        async let commandOutput = Self.output("/bin/ps", ["-o", "command=", "-p", pid])
        async let cwdOutput = Self.output("/usr/sbin/lsof", ["-a", "-p", pid, "-d", "cwd", "-Fn"])
        let (commandText, cwdText) = await (commandOutput, cwdOutput)
        var commands: [Int32: String] = [:]
        if let command = commandText?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
            commands[port.pid] = command
        }
        let cwd = cwdText?.split(whereSeparator: \.isNewline).first { $0.first == "n" }
        let directory = cwd.map { String($0.dropFirst()) }
        let directories = directory.flatMap { $0.isEmpty ? nil : [port.pid: $0] } ?? [:]
        return Self.applyingDetails([port], commands: commands, cwds: directories)[0]
    }

    /// Resolve all distinct PIDs with one ps call and one lsof call, preserving input order.
    public func enrich(_ ports: [ListeningPort]) async -> [ListeningPort] {
        let pids = Set(ports.map(\.pid).filter { $0 > 0 }).sorted()
        guard !pids.isEmpty else { return ports }
        let selection = pids.map { String($0) }.joined(separator: ",")
        async let commandOutput = Self.output("/bin/ps", ["-o", "pid=,command=", "-p", selection])
        async let cwdOutput = Self.output("/usr/sbin/lsof", ["-a", "-p", selection, "-d", "cwd", "-Fpn"])
        let (commandText, cwdText) = await (commandOutput, cwdOutput)
        return Self.applyingDetails(ports, commands: Self.parseCommands(commandText ?? ""),
                                    cwds: Self.parseCwd(cwdText ?? ""))
    }

    public static func parseLsof(_ output: String) -> [ListeningPort] {
        var pid: Int32?
        var name = ""
        var user = ""
        var addresses: [(port: Int, address: String)] = []
        var entries: [String: ListeningPort] = [:]
        let currentUser = NSUserName()

        func finishProcess() {
            guard let pid else { return }
            for endpoint in addresses {
                let entry = ListeningPort(port: endpoint.port, pid: pid, processName: name,
                                          user: user, address: endpoint.address,
                                          isSystem: isSystemProcess(name: name, user: user, currentUser: currentUser),
                                          isDocker: isDockerProcess(name: name, command: nil))
                if entries[entry.id] == nil || entry.address == "*" {
                    entries[entry.id] = entry
                }
            }
        }

        for line in output.split(whereSeparator: \.isNewline) {
            let value = String(line.dropFirst())
            switch line.first {
            case "p":
                finishProcess()
                pid = Int32(value).flatMap { $0 > 0 ? $0 : nil }
                name = ""
                user = ""
                addresses = []
            case "c": name = value
            case "L": user = value
            case "n":
                guard pid != nil, let colon = value.lastIndex(of: ":"),
                      let port = Int(value[value.index(after: colon)...]), (1...65535).contains(port) else { continue }
                let address = String(value[..<colon])
                guard !address.isEmpty else { continue }
                addresses.append((port, address))
            default: break // File descriptors and other fields do not reset process metadata.
            }
        }
        finishProcess()
        return entries.values.sorted { $0.port == $1.port ? $0.pid < $1.pid : $0.port < $1.port }
    }

    /// Parse process IDs and working-directory names from lsof -Fpn output.
    public static func parseCwd(_ output: String) -> [Int32: String] {
        var pid: Int32?
        var directories: [Int32: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let value = String(line.dropFirst())
            switch line.first {
            case "p": pid = Int32(value).flatMap { $0 > 0 ? $0 : nil }
            case "n":
                if let pid, !value.isEmpty { directories[pid] = value }
            default: break
            }
        }
        return directories
    }

    public static func isSystemProcess(name: String, user: String, currentUser: String) -> Bool {
        if user != currentUser && (user == "root" || user.hasPrefix("_")) { return true }
        return systemProcessNames.contains(name)
    }

    private static let systemProcessNames: Set<String> = [
        "ControlCenter", "rapportd", "sharingd", "launchd", "mDNSResponder", "AirPlayXPCHelper",
        "identityservicesd", "remoted", "cupsd", "WiFiAgent", "UserEventAgent",
        "Spotlight", "SpotlightNCService", "corespotlightd", "spotlightknowledged",
        "mds", "mds_stores", "mdworker", "mdworker_shared", "mdwrite",
    ]

    static func isDockerProcess(name: String, command: String?) -> Bool {
        switch name {
        case "com.docker.backend", "com.docker.vpnkit", "vpnkit-bridge", "docker-proxy", "OrbStack Helper", "limactl":
            return true
        case "ssh":
            // An unknown command is insufficient to classify ordinary SSH tunnels as Docker.
            guard let command = command?.lowercased() else { return false }
            return command.contains("colima") || command.contains("lima")
        default: return false
        }
    }

    static func parseCommands(_ output: String) -> [Int32: String] {
        var commands: [Int32: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard fields.count == 2, let pid = Int32(fields[0]), pid > 0 else { continue }
            let command = fields[1].trimmingCharacters(in: .whitespaces)
            if !command.isEmpty { commands[pid] = command }
        }
        return commands
    }

    static func applyingDetails(_ ports: [ListeningPort], commands: [Int32: String],
                                cwds: [Int32: String]) -> [ListeningPort] {
        ports.map { port in
            var enriched = port
            if let command = commands[port.pid] { enriched.command = command }
            if let cwd = cwds[port.pid] { enriched.cwd = cwd }
            enriched.isDocker = isDockerProcess(name: port.processName, command: enriched.command)
            return enriched
        }
    }

    private static func output(_ executable: String, _ arguments: [String]) async -> String? {
        guard let result = try? await Shell.run(executable, arguments), result.status == 0 else { return nil }
        return result.stdout
    }
}
