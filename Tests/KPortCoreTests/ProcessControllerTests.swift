import Foundation

func registerProcessControllerTests() {
    test("treePIDs includes descendants and group") {
        let table = ProcessController.parseProcessTable("""
          100 1 100 501
          101 100 100 501
          102 101 100 501
          103 1 100 501
          200 1 200 501
        """)
        expectEqual(Set(ProcessController.treePIDs(root: 100, table: table, includeGroup: true)), [100, 101, 102, 103])
        expectEqual(Set(ProcessController.treePIDs(root: 100, table: table, includeGroup: false)), [100, 101, 102])
    }

    test("decodeWaitStatus") {
        expectEqual(ProcessController.decodeWaitStatus(3 << 8), 3)
        expectEqual(ProcessController.decodeWaitStatus(15), 143)
    }

    test("shellQuote") {
        expectEqual(ProcessController.shellQuote("a'b"), "'a'\\''b'")
    }

    test("LogBuffer ring + partial lines + ANSI strip") {
        let b = LogBuffer(capacity: 3)
        b.append("a\nb\nc\nd\ne")
        expectEqual(b.snapshot(), ["c", "d", "e"])
        b.append("f\n\u{1B}[32mgreen\u{1B}[0m\n")
        expectEqual(b.snapshot(), ["d", "ef", "green"])
    }

    test("start captures log, stop kills whole tree") {
        let pc = ProcessController()
        pc.gracePeriod = 1
        let exitCode = UnsafeSendableBox<Int32?>(nil)
        pc.onExit = { _, code in exitCode.value = code }
        let svc = ServiceConfig(name: "t", directory: NSTemporaryDirectory(),
                                command: "echo hello-$KPORT_SERVICE; sleep 30 & sleep 31; wait")
        let proc = try pc.start(svc)
        try await Task.sleep(nanoseconds: 700_000_000)
        expect(proc.log.snapshot().contains { $0.contains("hello-t") }, "log: \(proc.log.snapshot())")
        let tree = ProcessController.treePIDs(root: proc.pid, table: ProcessController.processTable(), includeGroup: true)
        expect(tree.count >= 3, "tree \(tree)")
        await pc.stop(svc.id)
        try await Task.sleep(nanoseconds: 300_000_000)
        expect(proc.stopRequested)
        expect(exitCode.value != nil, "onExit not called")
        for p in tree { expect(!ProcessController.isAlive(p), "pid \(p) survived") }
    }

    test("start refuses missing folder") {
        let pc = ProcessController()
        do {
            try pc.start(ServiceConfig(name: "x", directory: "/nonexistent-kport", command: "true"))
            expect(false, "should throw")
        } catch {}
    }
}

final class UnsafeSendableBox<T>: @unchecked Sendable {
    var value: T
    init(_ v: T) { value = v }
}
