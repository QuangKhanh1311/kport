import Foundation

func registerProjectDetectorTests() {
    test("ProjectDetector finds vite frontend with pnpm") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        try fixture.write("frontend/package.json", #"{"scripts":{"dev":"vite","start":"vite preview"},"devDependencies":{"vite":"*"}}"#)
        try fixture.write("frontend/pnpm-lock.yaml", "lockfileVersion: 9")
        let suggestions = ProjectDetector().suggestions(in: fixture.root)
        expectEqual(suggestions.count, 1)
        guard let service = suggestions.first else { return }
        expectEqual(service.name, "frontend")
        expectEqual(service.directory, fixture.root.appendingPathComponent("frontend").path)
        expectEqual(service.kind, .command)
        expectEqual(service.command, "pnpm dev")
        expectEqual(service.ports, [5173])
        expectEqual(service.source, "package.json \"dev\" (vite)")
    }

    test("ProjectDetector finds FastAPI and activates a local virtualenv") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        try fixture.write("backend/pyproject.toml", "[project]\ndependencies = [\"fastapi\", \"uvicorn\"]")
        try fixture.write("backend/app/main.py", "app = None")
        try fixture.write("backend/.venv/bin/activate", "")
        let suggestions = ProjectDetector().suggestions(in: fixture.root)
        expectEqual(suggestions.count, 1)
        expectEqual(suggestions.first?.name, "backend")
        expectEqual(suggestions.first?.command, "source .venv/bin/activate && uvicorn app.main:app --reload")
        expectEqual(suggestions.first?.ports, [8000])
        expect(suggestions.first?.source.contains("FastAPI") == true)
        try fixture.write("backend/uv.lock", "")
        try fixture.write("backend/main.py", "app = None")
        expectEqual(ProjectDetector().suggestions(in: fixture.root).first?.command, "uv run uvicorn main:app --reload")
    }

    test("ProjectDetector finds Compose at the project root without duplicate markers") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        let yaml = """
        services:
          db:
            ports:
              - "5432:5432"
          cache:
            ports:
              - "127.0.0.1:6379:6379"
        """
        try fixture.write("compose.yaml", yaml)
        try fixture.write("docker-compose.yml", yaml)
        let suggestions = ProjectDetector().suggestions(in: fixture.root)
        expectEqual(suggestions.count, 1)
        expectEqual(suggestions.first?.kind, .compose)
        expectEqual(suggestions.first?.name, fixture.root.lastPathComponent)
        expectEqual(suggestions.first?.directory, fixture.root.path)
        expectEqual(suggestions.first?.command, "")
        expectEqual(suggestions.first?.ports, [5432, 6379])
    }

    test("ProjectDetector scans monorepo containers and respects the depth limit and exclusions") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        let package = #"{"scripts":{"dev":"next dev"},"dependencies":{"next":"*"}}"#
        try fixture.write("apps/web/package.json", package)
        try fixture.write("apps/api/go.mod", "module example/api")
        try fixture.write("apps/api/.env", "PORT=8080")
        try fixture.write("packages/ui/package.json", package)
        try fixture.write("services/auth/go.mod", "module example/auth")
        try fixture.write("package.json", package)
        try fixture.write("other/too-deep/package.json", package)
        try fixture.write("apps/web/too-deep/package.json", package)
        let skipped = ["node_modules", ".git", "dist", "build", ".venv", "venv", "target", ".next"]
        for name in skipped {
            try fixture.write("\(name)/package.json", package)
            try fixture.write("apps/\(name)/package.json", package)
        }
        let suggestions = ProjectDetector().suggestions(in: fixture.root)
        expectEqual(suggestions.map(\.name), [fixture.root.lastPathComponent, "api", "web", "ui", "auth"])
        expectEqual(suggestions.map(\.directory), ["", "apps/api", "apps/web", "packages/ui", "services/auth"].map {
            $0.isEmpty ? fixture.root.path : fixture.root.appendingPathComponent($0).path
        })
        expectEqual(suggestions.first(where: { $0.name == "api" })?.ports, [8080])
        expectEqual(suggestions.first(where: { $0.name == "auth" })?.ports, [])
        expectEqual(Set(suggestions).count, suggestions.count)
    }

    test("ProjectDetector package scripts and package managers use their preferred fallback") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        try fixture.write("bun/package.json", #"{"scripts":{"start":"node main.js","serve":"other"}}"#)
        try fixture.write("bun/bun.lock", "")
        try fixture.write("bun-binary/package.json", #"{"scripts":{"dev":"vite"}}"#)
        try fixture.write("bun-binary/bun.lockb", "")
        try fixture.write("yarn/package.json", #"{"scripts":{"dev":" ","serve":"astro dev"}}"#)
        try fixture.write("yarn/yarn.lock", "")
        try fixture.write("npm/package.json", #"{"scripts":{"start":"node main.js"}}"#)
        try fixture.write("broken/package.json", "{bad json}")
        try fixture.write("build-only/package.json", #"{"scripts":{"build":"vite build"}}"#)
        let services = ProjectDetector().suggestions(in: fixture.root)
        expectEqual(services.map(\.command), ["bun start", "bun dev", "npm run start", "yarn serve"])
        expectEqual(services.map(\.ports), [[], [5173], [], [4321]])
        try fixture.write("bun/pnpm-lock.yaml", "")
        expectEqual(ProjectDetector().suggestions(in: fixture.root).first?.command, "pnpm start")
    }

    test("ProjectDetector explicit script ports override env files and framework defaults") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        try fixture.write("package.json", #"{"scripts":{"dev":"vite"}}"#)
        try fixture.write(".env", "# PORT=9999\nMY_PORT=9998\nPORT=4100 # base")
        try fixture.write(".env.development", "export PORT='4201' # development\nPORT=70000")
        expectEqual(ProjectDetector().suggestions(in: fixture.root).first?.ports, [4201])
        try fixture.write(".env.local", "export PORT = \"4300\"\nPORT=not-a-number")
        expectEqual(ProjectDetector().suggestions(in: fixture.root).first?.ports, [4300])
        try fixture.write("package.json", #"{"scripts":{"dev":"PORT=4400 vite --port 4500"}}"#)
        expectEqual(ProjectDetector().suggestions(in: fixture.root).first?.ports, [4500])
    }

    test("ProjectDetector detects Django Flask Rust and Go markers") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        try fixture.write("django/manage.py", "")
        try fixture.write("django/requirements.txt", "flask\nfastapi")
        try fixture.write("flask/requirements.txt", "Flask==3.0")
        try fixture.write("flask/.venv/bin/activate", "")
        try fixture.write("rust/Cargo.toml", "[package]\nname = \"demo\"")
        try fixture.write("rust/src/main.rs", "fn main() {}")
        try fixture.write("rust/.env", "PORT=9000")
        try fixture.write("rust-bin/Cargo.toml", "[package]\nname = \"demo\"\n[[bin]]\npath = \"cli.rs\"")
        try fixture.write("rust-auto-bin/Cargo.toml", "[package]\nname = \"demo\"")
        try fixture.write("rust-auto-bin/src/bin/server/main.rs", "fn main() {}")
        try fixture.write("rust-lib/Cargo.toml", "[package]\nname = \"library\"")
        try fixture.write("rust-lib/src/lib.rs", "")
        try fixture.write("rust-no-auto/Cargo.toml", "[package]\nautobins = false")
        try fixture.write("rust-no-auto/src/main.rs", "")
        try fixture.write("go/go.mod", "module example/service")
        try fixture.write("no-entry/requirements.txt", "fastapi")
        let services = ProjectDetector().suggestions(in: fixture.root)
        expectEqual(services.map(\.name), ["django", "flask", "go", "rust", "rust-auto-bin", "rust-bin"])
        expectEqual(services.map(\.command), ["python manage.py runserver", "source .venv/bin/activate && flask run", "go run .", "cargo run", "cargo run", "cargo run"])
        expectEqual(services.map(\.ports), [[8000], [5000], [], [9000], [], []])
    }

    test("ProjectDetector disambiguates multiple services in one folder and tolerates missing roots") {
        let fixture = try ProjectDetectorFixture()
        defer { fixture.remove() }
        try fixture.write("package.json", #"{"scripts":{"dev":"vite"}}"#)
        try fixture.write("go.mod", "module example/service")
        try fixture.write("compose.yml", "services: {}")
        let services = ProjectDetector().suggestions(in: fixture.root)
        let name = fixture.root.lastPathComponent
        expectEqual(services.map(\.name), [name + "-compose", name + "-dev", name + "-go"])
        expectEqual(ProjectDetector().suggestions(in: fixture.root.appendingPathComponent("missing")), [])
    }

    test("ProjectDetector guessPort handles explicit flags and every framework") {
        for (script, port) in [("vite --port 1234", 1234), ("next dev -p 3001", 3001),
                               ("astro dev --port=4322", 4322), ("PORT=5001 node app.js", 5001),
                               ("cross-env PORT='5002' node app.js", 5002), ("vite -p=5174", 5174)] {
            expectEqual(ProjectDetector.guessPort(script: script, dependencies: []), port)
        }
        let frameworks: [(String, String, Int)] = [
            ("vite", "vite", 5173), ("next", "next dev", 3000), ("nuxt", "nuxi dev", 3000),
            ("astro", "astro dev", 4321), ("@angular/cli", "ng serve", 4200),
            ("react-scripts", "react-scripts start", 3000), ("@sveltejs/kit", "svelte-kit dev", 5173),
            ("@nestjs/core", "nest start --watch", 3000), ("express", "express", 3000),
            ("fastify", "fastify start", 3000), ("koa", "koa", 3000), ("hono", "hono", 3000),
            ("@remix-run/dev", "remix dev", 3000), ("gatsby", "gatsby develop", 8000),
            ("@storybook/react-vite", "storybook dev", 6006)
        ]
        for (dependency, script, port) in frameworks {
            expectEqual(ProjectDetector.guessPort(script: "node server.js", dependencies: [dependency]), port)
            expectEqual(ProjectDetector.guessPort(script: script, dependencies: []), port)
        }
        expectEqual(ProjectDetector.guessPort(script: "storybook dev", dependencies: ["vite"]), 6006)
        expectEqual(ProjectDetector.guessPort(script: "vite --port 65536", dependencies: []), 5173)
        expectEqual(ProjectDetector.guessPort(script: "node server.js --inspect-port 9229", dependencies: []), nil)
        expectEqual(ProjectDetector.guessPort(script: "MY_PORT=1234 node app.js", dependencies: []), nil)
        expectEqual(ProjectDetector.guessPort(script: "node app.js --port 0", dependencies: []), nil)
    }

    test("ProjectDetector compose parser handles host addresses defaults long syntax and isolation") {
        let yaml = """
        services:
          web:
            ports:
              - "5432:5432"
              - '127.0.0.1:6379:6379'
              - "8080:80/tcp" # comment
              - "${X:-3000}:3000"
              - "${Y-3001}:3000"
              - target: 80
                published: 8081
                protocol: tcp
              - published: "8082"
                target: 80
              - target: 80
                published: '${WEB_PORT:-8083}'
              - { target: 80, published: 8084, protocol: tcp }
              - "[::1]:8443:443"
              - "5432:5432"
            environment:
              published: 9999
              PORT: 9998
            expose:
              - "9997"
          other:
            ports: ["9000:90", '127.0.0.1:9001:91', {target: 92, published: 9002}]
            command: echo published: 9996
        """
        expectEqual(ProjectDetector.parseComposePorts(yaml), [3000, 3001, 5432, 6379, 8080, 8081, 8082, 8083, 8084, 8443, 9000, 9001, 9002])
    }

    test("ProjectDetector compose parser handles ranges indentless lists and invalid ports") {
        let yaml = """
        services:
          web:
            ports:
            - "8000-8002:80-82"
            - target: 80
              published: "8100-8101"
            - "1234"
            - target: 4321
            - "${UNKNOWN}:80"
            - "0:80"
            - "65536:80"
            - "-1:80"
            - "8202-8200:80-82"
            - "not-a-port:80"
            - "${NO_DEFAULT:?required}:80"
            volumes:
            - "9999:9999"
          unpublished:
            expose: ["2222"]
        """
        expectEqual(ProjectDetector.parseComposePorts(yaml), [8000, 8001, 8002, 8100, 8101])
        expectEqual(ProjectDetector.parseComposePorts(""), [])
        expectEqual(ProjectDetector.parseComposePorts("# ports:\n# - 1234:80\nservices: {}"), [])
    }
}

private struct ProjectDetectorFixture {
    let root: URL

    init() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("kport-detector-" + UUID().uuidString, isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func write(_ path: String, _ contents: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file, atomically: true, encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
