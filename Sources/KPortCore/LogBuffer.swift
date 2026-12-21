import Foundation

/// Thread-safe ring buffer of text lines.
public final class LogBuffer: @unchecked Sendable {
    public let capacity: Int
    private var lines: [String] = []
    private var partial = ""
    private let lock = NSLock()
    /// Incremented on every append; lets UI cheaply detect changes.
    public private(set) var revision = 0

    public init(capacity: Int = 500) { self.capacity = capacity }

    public func append(_ data: Data) {
        append(String(decoding: data, as: UTF8.self))
    }

    public func append(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        let combined = partial + text
        var parts = combined.components(separatedBy: "\n")
        partial = parts.removeLast()
        for line in parts { push(Self.stripANSI(line)) }
        if partial.count > 4096 { push(Self.stripANSI(partial)); partial = "" }
        revision &+= 1
    }

    public func appendLine(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        push(line)
        revision &+= 1
    }

    public func snapshot() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let all = partial.isEmpty ? lines : lines + [Self.stripANSI(partial)]
        return Array(all.suffix(capacity))
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        lines.removeAll(); partial = ""; revision &+= 1
    }

    private func push(_ line: String) {
        lines.append(line.replacingOccurrences(of: "\r", with: ""))
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    }

    static func stripANSI(_ s: String) -> String {
        guard s.contains("\u{1B}") else { return s }
        return s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }
}
