import Foundation

public struct ShellResult: Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
}

public enum Shell {
    /// Extra PATH entries so tools installed via Homebrew / Docker Desktop are found
    /// even when the app is launched from Finder (minimal PATH).
    public static let searchPath = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        "/Applications/Docker.app/Contents/Resources/bin",
    ].joined(separator: ":")

    /// Runs `executable` (absolute path, or a name resolved through `searchPath`) with `arguments`.
    /// Never throws for a non-zero exit; inspect `status`.
    public static func run(_ executable: String, _ arguments: [String], cwd: String? = nil,
                           timeout: TimeInterval = 30) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try runSync(executable, arguments, cwd: cwd, timeout: timeout)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    public static func runSync(_ executable: String, _ arguments: [String], cwd: String? = nil,
                               timeout: TimeInterval = 30) throws -> ShellResult {
        let p = Process()
        if executable.hasPrefix("/") {
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = [executable] + arguments
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath + ":" + (env["PATH"] ?? "")
        p.environment = env
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice

        // Drain pipes concurrently so large outputs don't deadlock.
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

        try p.run()
        let deadline = DispatchTime.now() + timeout
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        if done.wait(timeout: deadline) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 2)
        }
        group.wait()
        return ShellResult(status: p.terminationStatus,
                           stdout: String(decoding: outData, as: UTF8.self),
                           stderr: String(decoding: errData, as: UTF8.self))
    }
}
