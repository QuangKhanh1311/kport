import Foundation

func registerPortScannerTests() {
    test("lsof process blocks include multiple FDs, IPv6 and stable sorting") {
        let ports = PortScanner.parseLsof("""
        p420
        cnode
        Ldeveloper
        f19
        n127.0.0.1:5173
        f20
        n[::1]:8080
        p120
        cpython3
        Ldeveloper
        f7
        n*:3000
        p110
        cruby
        Ldeveloper
        f8
        n[::]:3000
        """)
        expectEqual(ports.map(\.id), ["110:3000", "120:3000", "420:5173", "420:8080"])
        expectEqual(ports.map(\.address), ["[::]", "*", "127.0.0.1", "[::1]"])
        expectEqual(ports.map(\.processName), ["ruby", "python3", "node", "node"])
        expect(ports.allSatisfy { $0.user == "developer" && $0.command == nil && $0.cwd == nil })
    }

    test("lsof deduplicates by PID and port and prefers wildcard in either order") {
        let ports = PortScanner.parseLsof("""
        p200
        cnode
        Ldeveloper
        f10
        n127.0.0.1:3000
        f11
        n[::1]:3000
        f12
        n*:3000
        f13
        n*:4000
        f14
        n127.0.0.1:4000
        p201
        cnode
        Ldeveloper
        f10
        n*:3000
        """)
        expectEqual(ports.map(\.id), ["200:3000", "201:3000", "200:4000"])
        expect(ports.allSatisfy { $0.address == "*" })
    }

    test("lsof empty and malformed fields do not leak process metadata") {
        expectEqual(PortScanner.parseLsof(""), [])
        let ports = PortScanner.parseLsof("""
        n*:9000
        pnot-a-pid
        cignored
        n*:9001
        p-1
        n*:9002
        p22
        cnode
        Ldeveloper
        nno-port
        n*:99999
        n*:0
        n:8080
        n*:invalid
        n*:3000
        p23
        n[::1]:3001
        p99999999999999999999
        n*:9003
        """)
        expectEqual(ports.map(\.id), ["22:3000", "23:3001"])
        expectEqual(ports.last?.processName, "")
        expectEqual(ports.last?.user, "")
    }

    test("lsof marks Docker forwarders and system process names") {
        let names = ["com.docker.backend", "com.docker.vpnkit", "vpnkit-bridge", "docker-proxy",
                     "OrbStack Helper", "limactl", "ssh", "node", "ControlCenter", "mds_stores"]
        let fixture = names.enumerated().map { index, name in
            "p\(100 + index)\nc\(name)\nLdeveloper\nf10\nn*:8000"
        }.joined(separator: "\n")
        let ports = PortScanner.parseLsof(fixture)
        expectEqual(ports.map(\.isDocker), [true, true, true, true, true, true, false, false, false, false])
        expectEqual(ports.map(\.isSystem), [false, false, false, false, false, false, false, false, true, true])
        expect(!PortScanner.isDockerProcess(name: "docker", command: "docker ps"))
    }

    test("system filtering distinguishes current, other and privileged users") {
        expect(!PortScanner.isSystemProcess(name: "node", user: "alice", currentUser: "alice"))
        expect(!PortScanner.isSystemProcess(name: "node", user: "bob", currentUser: "alice"))
        expect(PortScanner.isSystemProcess(name: "node", user: "root", currentUser: "alice"))
        expect(PortScanner.isSystemProcess(name: "node", user: "_daemon", currentUser: "alice"))
        expect(!PortScanner.isSystemProcess(name: "node", user: "root", currentUser: "root"))
        expect(!PortScanner.isSystemProcess(name: "node", user: "_daemon", currentUser: "_daemon"))
        expect(!PortScanner.isSystemProcess(name: "node", user: "", currentUser: "alice"))
        for name in ["ControlCenter", "rapportd", "sharingd", "launchd", "mDNSResponder", "AirPlayXPCHelper",
                     "identityservicesd", "remoted", "cupsd", "WiFiAgent", "UserEventAgent", "Spotlight",
                     "corespotlightd", "mds", "mdworker_shared"] {
            expect(PortScanner.isSystemProcess(name: name, user: "alice", currentUser: "alice"), name)
        }
        expect(!PortScanner.isSystemProcess(name: "SpotlightDevServer", user: "alice", currentUser: "alice"))
    }

    test("cwd parser associates paths with PIDs and preserves spaces") {
        expectEqual(PortScanner.parseCwd(""), [:])
        expectEqual(PortScanner.parseCwd("""
        n/orphan
        p100
        cnode
        fcwd
        n/Users/developer/My Project
        p200
        fcwd
        n/private/tmp
        p300
        fcwd
        pbad
        n/ignored
        p-1
        n/also-ignored
        p400
        n
        """), [100: "/Users/developer/My Project", 200: "/private/tmp"])
    }

    test("batch command parser preserves arguments and ignores missing processes") {
        expectEqual(PortScanner.parseCommands(""), [:])
        expectEqual(PortScanner.parseCommands("""
           100 /opt/homebrew/bin/node server.js --label two  words
          200   /usr/bin/ssh -L 8080:localhost:8080 colima
        invalid command
          -1 ignored
          300
        """), [100: "/opt/homebrew/bin/node server.js --label two  words",
                200: "/usr/bin/ssh -L 8080:localhost:8080 colima"])
    }

    test("enrichment applies shared PID details, preserves order and refines SSH") {
        let ports = [
            ListeningPort(port: 3000, pid: 10, processName: "node", user: "alice", address: "*"),
            ListeningPort(port: 8080, pid: 20, processName: "ssh", user: "alice", address: "[::1]"),
            ListeningPort(port: 3001, pid: 10, processName: "node", user: "alice", address: "*"),
            ListeningPort(port: 9000, pid: 30, processName: "ssh", user: "alice", address: "*", isDocker: true),
        ]
        let enriched = PortScanner.applyingDetails(ports, commands: [10: "node server.js", 20: "ssh colima", 30: "ssh example.org"],
                                                   cwds: [10: "/project", 20: "/Users/alice"])
        expectEqual(enriched.map(\.id), ports.map(\.id))
        expectEqual(enriched.map(\.command), ["node server.js", "ssh colima", "node server.js", "ssh example.org"])
        expectEqual(enriched.map(\.cwd), ["/project", "/Users/alice", "/project", nil])
        expectEqual(enriched.map(\.isDocker), [false, true, false, false])
        expect(PortScanner.isDockerProcess(name: "ssh", command: "ssh /Users/alice/.lima/default/ssh.config"))
        expect(!PortScanner.isDockerProcess(name: "ssh", command: nil))
        expectEqual(PortScanner.applyingDetails([ports[0]], commands: [:], cwds: [:]), [ports[0]])
    }

    test("empty batch enrichment returns without external commands") {
        let scanner: any PortScanning = PortScanner()
        _ = scanner
        let ports = await PortScanner().enrich([ListeningPort]())
        expectEqual(ports, [])
    }
}
