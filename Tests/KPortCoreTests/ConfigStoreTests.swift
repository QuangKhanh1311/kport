import Foundation

func registerConfigStoreTests() {
    test("ConfigStore missing file creates pretty default JSON") {
        try withConfigStoreDirectory { url in
            let store = ConfigStore(url: url)
            expectEqual(try store.load(), KPortConfig())
            let data = try Data(contentsOf: url)
            expectEqual(try JSONDecoder().decode(KPortConfig.self, from: data), KPortConfig())
            let text = String(decoding: data, as: UTF8.self)
            expect(text.contains("\n"))
            expect(text.range(of: "\"services\"")!.lowerBound < text.range(of: "\"version\"")!.lowerBound)
        }
    }

    test("ConfigStore round trip preserves ids and environment") {
        try withConfigStoreDirectory { url in
            let service = ServiceConfig(name: "API", group: "Project", kind: .compose,
                                        directory: "/fixture/project", command: "-f dev.yml",
                                        ports: [8080, 5432], env: ["TOKEN": "fixture", "MODE": "dev"])
            let value = KPortConfig(version: 2, services: [service])
            let store = ConfigStore(url: url)
            try store.save(value)
            expectEqual(store.config, value)
            expectEqual(try ConfigStore(url: url).load(), value)
        }
    }

    test("ConfigStore minimal service JSON uses model defaults") {
        try withConfigStoreDirectory { url in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"version":1,"services":[{"name":"web","directory":"/fixture/web"}]}"#.utf8).write(to: url)
            let value = try ConfigStore(url: url).load()
            expectEqual(value.services.count, 1)
            let service = value.services[0]
            expectEqual(service.name, "web")
            expectEqual(service.directory, "/fixture/web")
            expectEqual(service.group, "")
            expectEqual(service.kind, .command)
            expectEqual(service.command, "")
            expectEqual(service.ports, [])
            expectEqual(service.env, [:])
        }
    }

    test("ConfigStore corrupt file preserves disk and previous config") {
        try withConfigStoreDirectory { url in
            let store = ConfigStore(url: url)
            let original = KPortConfig(services: [ServiceConfig(name: "kept", directory: "/fixture", command: "run")])
            try store.save(original)
            let corrupt = Data("{broken JSON".utf8)
            try corrupt.write(to: url)
            do { _ = try store.load(); expect(false, "corrupt JSON should throw") } catch {}
            expectEqual(store.config, original)
            expectEqual(try Data(contentsOf: url), corrupt)
        }
    }

    test("ConfigStore upsert remove move and ordered groups") {
        try withConfigStoreDirectory { url in
            let store = ConfigStore(url: url)
            var a = ServiceConfig(name: "a", group: "one", directory: "/fixture", command: "a")
            let b = ServiceConfig(name: "b", directory: "/fixture", command: "b")
            let c = ServiceConfig(name: "c", group: "two", directory: "/fixture", command: "c")
            let d = ServiceConfig(name: "d", group: "one", directory: "/fixture", command: "d")
            for service in [a, b, c, d] { try store.upsert(service) }
            a.command = "updated"
            try store.upsert(a)
            expectEqual(store.config.services, [a, b, c, d])
            expectEqual(store.groups(), ["one", "two"])
            try store.move(fromOffsets: IndexSet([0, 2]), toOffset: 4)
            expectEqual(store.config.services, [b, d, a, c])
            try store.move(fromOffsets: IndexSet([3]), toOffset: 0)
            expectEqual(store.config.services, [c, b, d, a])
            expectEqual(store.groups(), ["two", "one"])
            try store.move(fromOffsets: IndexSet([1, 2]), toOffset: 2)
            expectEqual(store.config.services, [c, b, d, a])
            try store.remove(id: b.id)
            expectEqual(try ConfigStore(url: url).load().services, [c, d, a])
            do { try store.move(fromOffsets: IndexSet([9]), toOffset: 0); expect(false) } catch {}
            expectEqual(store.config.services, [c, d, a])
        }
    }

    test("ConfigStore watches atomic replacements and suppresses own saves") {
        try withConfigStoreDirectory { url in
            let store = ConfigStore(url: url)
            _ = try store.load()
            let changes = ConfigStoreTestEvents()
            store.onChange = { changes.record($0) }
            store.onError = { _ in changes.errors.signal() }
            store.startWatching()
            store.startWatching()
            defer { store.stopWatching() }
            let own = KPortConfig(services: [ServiceConfig(name: "own", directory: "/fixture", command: "run")])
            try store.save(own)
            expect(changes.changed.wait(timeout: .now() + 0.8) == .timedOut, "own save triggered onChange")
            for name in ["external one", "external two"] {
                let external = KPortConfig(services: [ServiceConfig(name: name, directory: "/fixture", command: "run")])
                try JSONEncoder().encode(external).write(to: url, options: .atomic)
                expect(changes.changed.wait(timeout: .now() + 2) == .success, "external replace was not observed")
                expectEqual(changes.latest, external)
                expectEqual(store.config, external)
            }
            let corrupt = Data("invalid".utf8)
            let before = store.config
            try corrupt.write(to: url, options: .atomic)
            expect(changes.errors.wait(timeout: .now() + 2) == .success, "decode error was not reported")
            expectEqual(store.config, before)
            expectEqual(try Data(contentsOf: url), corrupt)
            try store.save(own)
            expect(changes.changed.wait(timeout: .now() + 0.8) == .timedOut, "own replacement after external edit triggered onChange")
            store.stopWatching()
            store.stopWatching()
            try JSONEncoder().encode(own).write(to: url, options: .atomic)
            expect(changes.changed.wait(timeout: .now() + 0.6) == .timedOut, "callback after stopWatching")
        }
    }

    test("ConfigStore watcher re-arms after deletion and recreation") {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("KPORT-ConfigWatch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("services.json")
        let store = ConfigStore(url: url)
        _ = try store.load()
        let changes = ConfigStoreTestEvents()
        store.onChange = { changes.record($0) }
        store.startWatching()
        defer { store.stopWatching() }
        try FileManager.default.removeItem(at: url)
        try await Task.sleep(nanoseconds: 450_000_000)
        expect(!FileManager.default.fileExists(atPath: url.path), "watcher recreated a missing file")
        let value = KPortConfig(services: [ServiceConfig(name: "recreated", directory: "/fixture", command: "run")])
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        expect(changes.changed.wait(timeout: .now() + 2) == .success, "recreated file was not observed")
        expectEqual(store.config, value)
    }
}

private func withConfigStoreDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("KPORT-ConfigStore-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory.appendingPathComponent("nested/services.json"))
}

private final class ConfigStoreTestEvents: @unchecked Sendable {
    let changed = DispatchSemaphore(value: 0)
    let errors = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var value: KPortConfig?
    var latest: KPortConfig? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func record(_ config: KPortConfig) {
        lock.lock()
        value = config
        lock.unlock()
        changed.signal()
    }
}
