import Foundation

// Minimal test harness (no XCTest dependency). Tests are compiled together with KPortCore sources,
// so internal symbols are accessible.

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var currentTest = ""

func expect(_ cond: @autoclosure () -> Bool, _ msg: @autoclosure () -> String = "", file: String = #fileID, line: Int = #line) {
    if !cond() { failures += 1; print("  ✗ \(currentTest) \(file):\(line) \(msg())") }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, file: String = #fileID, line: Int = #line) {
    if a != b { failures += 1; print("  ✗ \(currentTest) \(file):\(line)\n      got:      \(a)\n      expected: \(b)") }
}

struct TestCase {
    let name: String
    let body: () async throws -> Void
}

/// Every test file appends to this list via `registerXxxTests()` called from main.swift.
nonisolated(unsafe) var allTests: [TestCase] = []

func test(_ name: String, _ body: @escaping () async throws -> Void) {
    allTests.append(TestCase(name: name, body: body))
}

func runAllTests() async -> Int32 {
    for t in allTests {
        currentTest = t.name
        let before = failures
        do { try await t.body() } catch { failures += 1; print("  ✗ \(t.name) threw \(error)") }
        print(failures == before ? "✓ \(t.name)" : "✗ \(t.name)")
    }
    print(failures == 0 ? "\nAll \(allTests.count) tests passed" : "\n\(failures) failure(s)")
    return failures == 0 ? 0 : 1
}
