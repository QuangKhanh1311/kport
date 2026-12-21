import Foundation

/// Finds runnable development services without executing project code.
public struct ProjectDetector: ProjectDetecting {
    public init() {}

    public func suggestions(in directory: URL) -> [ServiceSuggestion] {
        let root = directory.standardizedFileURL
        var folders = [root]
        let children = Self.subdirectories(in: root)
        folders += children
        for child in children where ["apps", "packages", "services"].contains(child.lastPathComponent) {
            folders += Self.subdirectories(in: child)
        }
        let suggestions = folders.flatMap { suggestionsInFolder($0) }
        return Array(Set(suggestions)).sorted {
            if $0.directory != $1.directory { return $0.directory < $1.directory }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.command < $1.command
        }
    }

    /// An explicit script port takes precedence over a recognized framework's default.
    public static func guessPort(script: String, dependencies: Set<String>) -> Int? {
        explicitPort(in: script) ?? framework(script: script, dependencies: dependencies)?.port
    }

    /// Returns unique, sorted host ports; container-only ports have no fixed host port.
    public static func parseComposePorts(_ yaml: String) -> [Int] {
        var ports = Set<Int>()
        var portsIndent: Int?
        for raw in yaml.components(separatedBy: .newlines) {
            let line = withoutComment(raw)
            let content = line.trimmingCharacters(in: .whitespaces)
            if content.isEmpty { continue }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            if let active = portsIndent,
               indent < active || (indent == active && !content.hasPrefix("-")) {
                portsIndent = nil
            }
            if let value = capture(#"^ports\s*:\s*(.*)$"#, in: content) {
                portsIndent = indent
                if value.hasPrefix("[") && value.hasSuffix("]") {
                    for entry in commaSeparated(String(value.dropFirst().dropLast())) {
                        ports.formUnion(composeEntryPorts(entry))
                    }
                }
                continue
            }
            guard portsIndent != nil else { continue }
            if content.hasPrefix("-") {
                ports.formUnion(composeEntryPorts(String(content.dropFirst())))
            } else if let published = capture(#"^published\s*:\s*(.+)$"#, in: content) {
                ports.formUnion(portRange(resolveDefaults(unquote(published))))
            }
        }
        return ports.sorted()
    }

    private func suggestionsInFolder(_ folder: URL) -> [ServiceSuggestion] {
        let name = folder.lastPathComponent
        let envPort = Self.environmentPort(in: folder)
        var found: [(suggestion: ServiceSuggestion, suffix: String)] = []
        func add(_ command: String, port: Int?, source: String, suffix: String, kind: ServiceKind = .command,
                 ports: [Int]? = nil) {
            found.append((ServiceSuggestion(name: name, kind: kind, directory: folder.path,
                                            command: command, ports: ports ?? port.map { [$0] } ?? [], source: source), suffix))
        }

        if let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
           let package = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let scripts = package["scripts"] as? [String: String],
           let scriptName = ["dev", "start", "serve"].first(where: { !(scripts[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
           let script = scripts[scriptName] {
            var dependencies = Set<String>()
            for key in ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] {
                if let entries = package[key] as? [String: Any] { dependencies.formUnion(entries.keys) }
            }
            let framework = Self.framework(script: script, dependencies: dependencies)
            let manager: String
            if Self.exists("pnpm-lock.yaml", in: folder) { manager = "pnpm" }
            else if Self.exists("bun.lockb", in: folder) || Self.exists("bun.lock", in: folder) { manager = "bun" }
            else if Self.exists("yarn.lock", in: folder) { manager = "yarn" }
            else { manager = "npm run" }
            add("\(manager) \(scriptName)", port: Self.explicitPort(in: script) ?? envPort ?? framework?.port,
                source: "package.json \"\(scriptName)\"" + (framework.map { " (\($0.name))" } ?? ""), suffix: scriptName)
        }

        func pythonCommand(_ command: String) -> String {
            if Self.exists("uv.lock", in: folder) { return "uv run " + command }
            if Self.exists(".venv/bin/activate", in: folder) { return "source .venv/bin/activate && " + command }
            return command
        }
        let pythonMarkers = ["pyproject.toml", "requirements.txt"].filter { Self.exists($0, in: folder) }
        let pythonText = pythonMarkers.compactMap { Self.read($0, in: folder) }.joined(separator: "\n").lowercased()
        if Self.exists("manage.py", in: folder) {
            add(pythonCommand("python manage.py runserver"), port: envPort ?? 8000, source: "manage.py (Django)", suffix: "runserver")
        } else if Self.capture(#"\b(?:fastapi|uvicorn)\b"#, in: pythonText) != nil,
                  Self.exists("main.py", in: folder) || Self.exists("app/main.py", in: folder) {
            let module = Self.exists("main.py", in: folder) ? "main:app" : "app.main:app"
            add(pythonCommand("uvicorn \(module) --reload"), port: envPort ?? 8000,
                source: "\(pythonMarkers.joined(separator: ", ")) (FastAPI/uvicorn)", suffix: "uvicorn")
        } else if Self.capture(#"\bflask\b"#, in: pythonText) != nil {
            add(pythonCommand("flask run"), port: envPort ?? 5000,
                source: "\(pythonMarkers.joined(separator: ", ")) (Flask)", suffix: "flask")
        }
        if let cargo = Self.read("Cargo.toml", in: folder), Self.hasRustBinary(cargo, in: folder) {
            add("cargo run", port: envPort, source: "Cargo.toml (binary)", suffix: "cargo")
        }
        if Self.exists("go.mod", in: folder) {
            add("go run .", port: envPort, source: "go.mod", suffix: "go")
        }
        // Compose selects one default file per project, even if both naming variants exist.
        if let marker = ["compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml"].first(where: { Self.exists($0, in: folder) }),
           let yaml = Self.read(marker, in: folder) {
            add("", port: nil, source: marker, suffix: "compose", kind: .compose, ports: Self.parseComposePorts(yaml))
        }
        return found.map { entry in
            var suggestion = entry.suggestion
            if found.count > 1 { suggestion.name += "-" + entry.suffix }
            return suggestion
        }
    }

    private static func subdirectories(in directory: URL) -> [URL] {
        let skipped: Set<String> = ["node_modules", ".git", "dist", "build", ".venv", "venv", "target", ".next"]
        let children = (try? FileManager.default.contentsOfDirectory(at: directory,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        // FileManager may return canonical /private paths for a root under /var.
        // Preserve the caller's absolute path consistently for root and descendants.
        return children.filter {
            guard !skipped.contains($0.lastPathComponent),
                  let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }.map { directory.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
            .sorted { $0.path < $1.path }
    }

    private static func exists(_ path: String, in folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    private static func environmentPort(in folder: URL) -> Int? {
        var result: Int?
        // Local settings override development settings, which override the base file.
        for marker in [".env", ".env.development", ".env.local"] {
            guard let text = read(marker, in: folder) else { continue }
            for line in text.components(separatedBy: .newlines) {
                if let value = capture(#"^\s*(?:export\s+)?PORT\s*=\s*(.*?)\s*$"#, in: withoutComment(line)),
                   let port = validPort(unquote(value)) { result = port }
            }
        }
        return result
    }

    private static func explicitPort(in script: String) -> Int? {
        for pattern in [#"(?:^|\s)(?:--port|-p)(?:\s+|=)["']?(\d+)["']?(?=\s|$|[;&|])"#,
                        #"(?:^|[\s;&|])PORT=["']?(\d+)["']?(?=\s|$|[;&|])"#] {
            if let value = capture(pattern, in: script), let port = validPort(value) { return port }
        }
        return nil
    }

    private static func framework(script: String, dependencies: Set<String>) -> (name: String, port: Int)? {
        let deps = Set(dependencies.map { $0.lowercased() })
        let script = script.lowercased()
        let frameworks: [(String, Int, [String], String)] = [
            ("vite", 5173, ["vite"], #"\bvite\b"#),
            ("next", 3000, ["next"], #"\bnext\b"#),
            ("nuxt", 3000, ["nuxt", "nuxt3"], #"\b(?:nuxt|nuxi)\b"#),
            ("astro", 4321, ["astro"], #"\bastro\b"#),
            ("angular", 4200, ["@angular/cli"], #"\bng\s+serve\b"#),
            ("react-scripts", 3000, ["react-scripts"], #"\breact-scripts\b"#),
            ("sveltekit", 5173, ["@sveltejs/kit"], #"\bsvelte-kit\b"#),
            ("nest", 3000, ["@nestjs/core", "@nestjs/cli", "nest"], #"\bnest\b"#),
            ("express", 3000, ["express"], #"\bexpress\b"#),
            ("fastify", 3000, ["fastify"], #"\bfastify\b"#),
            ("koa", 3000, ["koa"], #"\bkoa\b"#),
            ("hono", 3000, ["hono"], #"\bhono\b"#),
            ("remix", 3000, ["@remix-run/dev", "@remix-run/react", "remix"], #"\bremix\b"#),
            ("gatsby", 8000, ["gatsby"], #"\bgatsby\b"#),
            ("storybook", 6006, ["storybook", "@storybook/cli", "@storybook/react", "@storybook/core"], #"\b(?:start-)?storybook\b"#)
        ]
        // The command identifies the framework when a package contains multiple toolchains.
        if let match = frameworks.first(where: { capture($0.3, in: script) != nil }) { return (match.0, match.1) }
        if let match = frameworks.first(where: { !deps.isDisjoint(with: $0.2) }) { return (match.0, match.1) }
        if deps.contains(where: { $0.hasPrefix("@storybook/") }) { return ("storybook", 6006) }
        return nil
    }

    private static func hasRustBinary(_ manifest: String, in folder: URL) -> Bool {
        let manifest = manifest.components(separatedBy: .newlines).map(withoutComment).joined(separator: "\n")
        if capture(#"(?m)^\s*\[\[\s*bin\s*\]\]"#, in: manifest) != nil { return true }
        if capture(#"(?m)^\s*autobins\s*=\s*false\b"#, in: manifest) != nil { return false }
        if exists("src/main.rs", in: folder) { return true }
        let bin = folder.appendingPathComponent("src/bin")
        let entries = (try? FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)) ?? []
        return entries.contains { exists($0.lastPathComponent, in: bin) && $0.pathExtension == "rs" || exists("main.rs", in: $0) }
    }

    private static func composeEntryPorts(_ entry: String) -> [Int] {
        let value = resolveDefaults(unquote(entry.trimmingCharacters(in: .whitespaces)))
        if let published = capture(#"(?:^|[,{]\s*)published\s*:\s*([^,}]+)"#, in: value) {
            return portRange(unquote(published))
        }
        // Long syntax target entries do not publish a host port on their own.
        if capture(#"^\s*(?:target|host_ip|protocol|mode|name)\s*:"#, in: value) != nil { return [] }
        let mapping = value.components(separatedBy: "/")[0].components(separatedBy: ":")
        guard mapping.count >= 2 else { return [] }
        return portRange(mapping[mapping.count - 2])
    }

    private static func resolveDefaults(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\$\{[A-Za-z_][A-Za-z0-9_]*(?::-|-)(\d+)\}"#) else { return value }
        return regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "$1")
    }

    private static func validPort(_ value: String) -> Int? {
        let value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(value), (1...65535).contains(port) else { return nil }
        return port
    }

    private static func portRange(_ value: String) -> [Int] {
        let bounds = value.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if bounds.count == 1 { return validPort(value).map { [$0] } ?? [] }
        guard bounds.count == 2, let start = validPort(bounds[0]), let end = validPort(bounds[1]), start <= end else { return [] }
        return Array(start...end)
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: match.numberOfRanges > 1 ? 1 : 0), in: text) else { return nil }
        return String(text[range])
    }

    private static func unquote(_ value: String) -> String {
        let value = value.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, (first == "\"" || first == "'"), value.last == first {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func withoutComment(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        for index in line.indices {
            let char = line[index]
            if escaped { escaped = false; continue }
            if char == "\\", quote == "\"" { escaped = true; continue }
            if let active = quote {
                if char == active { quote = nil }
            } else if char == "\"" || char == "'" { quote = char }
            else if char == "#", index == line.startIndex || line[line.index(before: index)].isWhitespace {
                return String(line[..<index])
            }
        }
        return line
    }

    private static func commaSeparated(_ value: String) -> [String] {
        var quote: Character?
        var depth = 0
        var result: [String] = []
        var start = value.startIndex
        for index in value.indices {
            let char = value[index]
            if let active = quote {
                if char == active { quote = nil }
            } else if char == "\"" || char == "'" { quote = char }
            else if char == "{" || char == "[" { depth += 1 }
            else if char == "}" || char == "]" { depth -= 1 }
            else if char == ",", depth == 0 {
                result.append(String(value[start..<index]))
                start = value.index(after: index)
            }
        }
        result.append(String(value[start...]))
        return result
    }
}
