import Foundation

public final class ConfigStore: @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/KPORT/services.json")
    }

    private let url: URL
    private let lock = NSLock()
    private let watchQueue = DispatchQueue(label: "KPORT.ConfigStore.watch")
    private var storedConfig = KPortConfig()
    private var changeHandler: (@Sendable (KPortConfig) -> Void)?
    private var errorHandler: (@Sendable (Error) -> Void)?
    private var lastWrittenData: Data?
    private var lastObservedData: Data?
    private var source: DispatchSourceFileSystemObject?
    private var generation: UUID?
    private var pendingReload: DispatchWorkItem?

    public private(set) var config: KPortConfig {
        get { locked { storedConfig } }
        set { locked { storedConfig = newValue } }
    }

    /// Callbacks run on the store's serial watch queue, outside its lock.
    public var onChange: (@Sendable (KPortConfig) -> Void)? {
        get { locked { changeHandler } }
        set { locked { changeHandler = newValue } }
    }

    public var onError: (@Sendable (Error) -> Void)? {
        get { locked { errorHandler } }
        set { locked { errorHandler = newValue } }
    }

    public init(url: URL = ConfigStore.defaultURL) { self.url = url }

    deinit { stopWatching() }

    @discardableResult
    public func load() throws -> KPortConfig {
        try locked {
            do {
                let data = try Data(contentsOf: url)
                let decoded = try JSONDecoder().decode(KPortConfig.self, from: data)
                storedConfig = decoded
                lastObservedData = data
                if data != lastWrittenData { lastWrittenData = nil }
                return decoded
            } catch CocoaError.fileReadNoSuchFile {
                let empty = KPortConfig()
                try saveLocked(empty)
                return empty
            }
        }
    }

    public func save(_ config: KPortConfig) throws {
        try locked { try saveLocked(config) }
    }

    public func upsert(_ service: ServiceConfig) throws {
        try locked {
            var next = storedConfig
            if let index = next.services.firstIndex(where: { $0.id == service.id }) {
                next.services[index] = service
            } else {
                next.services.append(service)
            }
            try saveLocked(next)
        }
    }

    public func remove(id: UUID) throws {
        try locked {
            var next = storedConfig
            next.services.removeAll { $0.id == id }
            try saveLocked(next)
        }
    }

    /// Destination is an insertion offset in the original array, as in SwiftUI's move.
    public func move(fromOffsets: IndexSet, toOffset: Int) throws {
        try locked {
            var next = storedConfig
            let count = next.services.count
            guard (0...count).contains(toOffset), fromOffsets.allSatisfy({ (0..<count).contains($0) }) else {
                throw KPortError.refused("Invalid service move offsets")
            }
            let moved = fromOffsets.map { next.services[$0] }
            let insertion = toOffset - fromOffsets.filter { $0 < toOffset }.count
            for index in fromOffsets.reversed() { next.services.remove(at: index) }
            next.services.insert(contentsOf: moved, at: insertion)
            try saveLocked(next)
        }
    }

    public func groups() -> [String] {
        locked {
            var seen = Set<String>()
            return storedConfig.services.compactMap {
                !$0.group.isEmpty && seen.insert($0.group).inserted ? $0.group : nil
            }
        }
    }

    public func startWatching() {
        locked {
            guard generation == nil else { return }
            let token = UUID()
            generation = token
            armLocked(token)
        }
    }

    public func stopWatching() {
        locked {
            generation = nil
            pendingReload?.cancel()
            pendingReload = nil
            source?.cancel()
            source = nil
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func saveLocked(_ config: KPortConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        lastWrittenData = data
        lastObservedData = data
        storedConfig = config
    }

    private func armLocked(_ token: UUID) {
        guard generation == token, source == nil else { return }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            retryArmLocked(token)
            return
        }
        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: handle.fileDescriptor, eventMask: [.write, .delete, .rename, .extend], queue: watchQueue)
        watcher.setCancelHandler { try? handle.close() }
        watcher.setEventHandler { [weak self, weak watcher] in
            guard let self, let watcher else { return }
            self.locked {
                guard self.generation == token else { return }
                let events = watcher.data
                if events.contains(.delete) || events.contains(.rename) {
                    watcher.cancel()
                    self.source = nil
                    self.retryArmLocked(token)
                }
                self.scheduleReloadLocked(token)
            }
        }
        source = watcher
        watcher.resume()
        // Also covers edits that occurred while the old inode was detached.
        scheduleReloadLocked(token)
    }

    private func retryArmLocked(_ token: UUID) {
        watchQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.locked { self.armLocked(token) }
        }
    }

    private func scheduleReloadLocked(_ token: UUID) {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reloadWatched(token) }
        pendingReload = work
        watchQueue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func reloadWatched(_ token: UUID) {
        var change: (KPortConfig, (@Sendable (KPortConfig) -> Void))?
        var failure: (Error, (@Sendable (Error) -> Void))?
        locked {
            guard generation == token else { return }
            do {
                let data = try Data(contentsOf: url)
                guard data != lastObservedData, data != lastWrittenData else { return }
                let decoded = try JSONDecoder().decode(KPortConfig.self, from: data)
                storedConfig = decoded
                lastObservedData = data
                lastWrittenData = nil
                if let changeHandler { change = (decoded, changeHandler) }
            } catch {
                if let errorHandler { failure = (error, errorHandler) }
            }
        }
        if let (value, callback) = change { callback(value) }
        if let (error, callback) = failure { callback(error) }
    }
}
