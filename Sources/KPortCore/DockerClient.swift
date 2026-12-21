import Foundation

public struct DockerClient: DockerControlling {
    private let dockerPath: String

    public init(dockerPath: String? = nil) {
        if let dockerPath {
            self.dockerPath = (dockerPath as NSString).expandingTildeInPath
        } else {
            let candidates = [
                "/usr/local/bin/docker",
                "/opt/homebrew/bin/docker",
                "/Applications/Docker.app/Contents/Resources/bin/docker",
                ("~/.orbstack/bin/docker" as NSString).expandingTildeInPath,
            ]
            self.dockerPath = candidates.first { FileManager.default.fileExists(atPath: $0) } ?? "docker"
        }
    }

    public func isAvailable() async -> Bool {
        do {
            let result = try await Shell.run(dockerPath, ["info", "--format", "{{.ServerVersion}}"], timeout: 5)
            return result.status == 0 && !result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } catch {
            return false
        }
    }

    public func containers() async throws -> [DockerContainer] {
        let result = try await run(["ps", "-a", "--no-trunc", "--format", "{{json .}}"])
        return result.stdout.split(whereSeparator: { $0.isNewline }).compactMap { Self.parsePSLine(String($0)) }
    }

    public func start(_ containerID: String) async throws {
        _ = try await run(["start", containerID])
    }

    public func stop(_ containerID: String) async throws {
        _ = try await run(["stop", containerID])
    }

    public func restart(_ containerID: String) async throws {
        _ = try await run(["restart", containerID])
    }

    public func composeUp(directory: String, extraArgs: String) async throws {
        _ = try await run(["compose"] + Self.splitArgs(extraArgs) + ["up", "-d"],
                          cwd: (directory as NSString).expandingTildeInPath, timeout: 300)
    }

    public func composeDown(directory: String, extraArgs: String) async throws {
        _ = try await run(["compose"] + Self.splitArgs(extraArgs) + ["down"],
                          cwd: (directory as NSString).expandingTildeInPath)
    }

    public func composeStop(project: String) async throws {
        _ = try await run(["compose", "-p", project, "stop"])
    }

    public func composeStart(project: String) async throws {
        _ = try await run(["compose", "-p", project, "start"])
    }

    private func run(_ arguments: [String], cwd: String? = nil, timeout: TimeInterval = 30) async throws -> ShellResult {
        let result = try await Shell.run(dockerPath, arguments, cwd: cwd, timeout: timeout)
        guard result.status == 0 else {
            throw KPortError.commandFailed(command: ([dockerPath] + arguments).joined(separator: " "),
                                           status: result.status, stderr: result.stderr)
        }
        return result
    }

    /// Host-side published ports only; duplicate IPv4/IPv6 mappings collapse to one port.
    public static func parsePorts(_ s: String) -> [Int] {
        var ports = Set<Int>()
        for mapping in s.split(separator: ",") {
            let sides = mapping.components(separatedBy: "->")
            guard sides.count == 2, !sides[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let host = sides[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let portPart = host.lastIndex(of: ":").map { String(host[host.index(after: $0)...]) } ?? host
            let bounds = portPart.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(bounds.count), let first = Int(bounds[0]), (1...65535).contains(first) else { continue }
            if bounds.count == 1 {
                ports.insert(first)
            } else if let last = Int(bounds[1]), (first...65535).contains(last) {
                ports.formUnion(first...last)
            }
        }
        return ports.sorted()
    }

    /// Docker separates labels with commas. Only the first equals sign separates key and value.
    public static func parseLabels(_ s: String) -> [String: String] {
        var labels: [String: String] = [:]
        for label in s.split(separator: ",") {
            guard let separator = label.firstIndex(of: "=") else { continue }
            let key = label[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            labels[key] = String(label[label.index(after: separator)...])
        }
        return labels
    }

    public static func parsePSLine(_ line: String) -> DockerContainer? {
        guard let data = line.data(using: .utf8),
              let entry = try? JSONDecoder().decode(PSLine.self, from: data),
              !entry.ID.isEmpty, !entry.Names.isEmpty else { return nil }
        let labels = parseLabels(entry.Labels ?? "")
        return DockerContainer(id: entry.ID, name: entry.Names, image: entry.Image,
                               state: entry.State, status: entry.Status, ports: parsePorts(entry.Ports ?? ""),
                               composeProject: labels["com.docker.compose.project"],
                               composeWorkingDir: labels["com.docker.compose.project.working_dir"],
                               composeService: labels["com.docker.compose.service"])
    }

    /// Splits simple shell-style arguments without performing variable expansion or executing a shell.
    /// Single/double quotes can contain whitespace; backslashes escape characters outside single quotes.
    /// Unclosed quotes consume the remaining text, and a trailing backslash is kept literally.
    public static func splitArgs(_ s: String) -> [String] {
        var arguments: [String] = []
        var argument = ""
        var quote: Character?
        var escaped = false
        var hasArgument = false

        for character in s {
            if escaped {
                // Within double quotes, preserve backslashes before ordinary characters.
                if quote == "\"" && !["\"", "\\", "$", "`"].contains(character) {
                    argument.append("\\")
                }
                argument.append(character)
                escaped = false
            } else if quote == "'" {
                if character == "'" { quote = nil } else { argument.append(character) }
            } else if character == "\\" {
                escaped = true
                hasArgument = true
            } else if let activeQuote = quote {
                if character == activeQuote { quote = nil } else { argument.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                hasArgument = true
            } else if character.isWhitespace {
                if hasArgument {
                    arguments.append(argument)
                    argument = ""
                    hasArgument = false
                }
            } else {
                argument.append(character)
                hasArgument = true
            }
        }
        if escaped { argument.append("\\") }
        if hasArgument { arguments.append(argument) }
        return arguments
    }

    /// Compose projects sort by name, followed by standalone containers. Input order is kept within each group.
    public static func group(_ containers: [DockerContainer]) -> [(project: String?, containers: [DockerContainer])] {
        var projects: [String: [DockerContainer]] = [:]
        var standalone: [DockerContainer] = []
        for container in containers {
            if let project = container.composeProject {
                projects[project, default: []].append(container)
            } else {
                standalone.append(container)
            }
        }
        var groups: [(project: String?, containers: [DockerContainer])] = projects.keys.sorted().map {
            (project: $0, containers: projects[$0] ?? [])
        }
        if !standalone.isEmpty { groups.append((project: nil, containers: standalone)) }
        return groups
    }

    private struct PSLine: Decodable {
        let ID: String
        let Names: String
        let Image: String
        let State: String
        let Status: String
        let Ports: String?
        let Labels: String?
    }
}
