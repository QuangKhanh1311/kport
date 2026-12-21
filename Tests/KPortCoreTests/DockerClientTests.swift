import Foundation

func registerDockerClientTests() {
    let composeLine = #"{"ID":"8a4f1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef","Names":"paper-db-1","Image":"postgres:16","State":"running","Status":"Up 2 hours (healthy)","Ports":"0.0.0.0:5432->5432/tcp, :::5432->5432/tcp","Labels":"a=b,com.docker.compose.project=paper,com.docker.compose.project.working_dir=/Users/dev/paper=work,com.docker.compose.service=db","Command":"\"docker-entrypoint.sh postgres\""}"#
    let standaloneLine = #"{"ID":"redis-id","Names":"local-redis","Image":"redis:7","State":"running","Status":"Up 5 minutes","Ports":"6379/tcp, 0.0.0.0:8000-8001->8000-8001/tcp","Labels":"owner=developer"}"#
    let exitedLine = #"{"ID":"old-id","Names":"old-worker","Image":"worker:dev","State":"exited","Status":"Exited (0) 3 days ago","Ports":"","Labels":"com.docker.compose.project=archive,com.docker.compose.service=worker"}"#

    test("DockerClient parsePSLine maps compose JSON") {
        let container = DockerClient.parsePSLine(composeLine)
        expectEqual(container, DockerContainer(
            id: "8a4f1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef",
            name: "paper-db-1", image: "postgres:16", state: "running", status: "Up 2 hours (healthy)",
            ports: [5432], composeProject: "paper", composeWorkingDir: "/Users/dev/paper=work", composeService: "db"))
        expectEqual(container?.isRunning, true)
    }

    test("DockerClient parsePSLine maps standalone and exited JSON") {
        expectEqual(DockerClient.parsePSLine(standaloneLine), DockerContainer(
            id: "redis-id", name: "local-redis", image: "redis:7", state: "running",
            status: "Up 5 minutes", ports: [8000, 8001]))
        let exited = DockerClient.parsePSLine(exitedLine)
        expectEqual(exited, DockerContainer(
            id: "old-id", name: "old-worker", image: "worker:dev", state: "exited",
            status: "Exited (0) 3 days ago", ports: [], composeProject: "archive", composeService: "worker"))
        expectEqual(exited?.isRunning, false)
    }

    test("DockerClient parsePSLine handles absent ports and labels") {
        let line = #"{"ID":"id","Names":"worker","Image":"worker:dev","State":"created","Status":"Created"}"#
        expectEqual(DockerClient.parsePSLine(line), DockerContainer(
            id: "id", name: "worker", image: "worker:dev", state: "created", status: "Created", ports: []))
    }

    test("DockerClient parsePSLine rejects malformed records") {
        for line in ["", "not JSON", "{}", "[]", #"{"ID":17}"#,
                     #"{"ID":"id","Names":"worker","Image":"image","State":"running","Status":"Up","Ports":123}"#,
                     #"{"ID":"","Names":"worker","Image":"image","State":"running","Status":"Up"}"#,
                     #"{"ID":"id","Names":"","Image":"image","State":"running","Status":"Up"}"#] {
            expect(DockerClient.parsePSLine(line) == nil, "accepted malformed line: \(line)")
        }
    }

    test("DockerClient parsePorts expands and deduplicates published ports") {
        expectEqual(DockerClient.parsePorts(
            "0.0.0.0:5432->5432/tcp, :::5432->5432/tcp, 6379/tcp, 0.0.0.0:8000-8001->8000-8001/tcp"),
            [5432, 8000, 8001])
        expectEqual(DockerClient.parsePorts(
            "[::1]:9000-9002->80-82/tcp, 127.0.0.1:9001->81/tcp, :::53->53/udp, 0.0.0.0:4000->3000/tcp"),
            [53, 4000, 9000, 9001, 9002])
        expectEqual(DockerClient.parsePorts(" 127.0.0.1:65535->80/tcp, 0.0.0.0:1-1->1/tcp "), [1, 65535])
    }

    test("DockerClient parsePorts ignores unpublished and invalid ports") {
        expectEqual(DockerClient.parsePorts(""), [])
        expectEqual(DockerClient.parsePorts("6379/tcp, 8000-8001/tcp, 53/udp"), [])
        expectEqual(DockerClient.parsePorts(
            "invalid, 0.0.0.0:0->80/tcp, :::65536->80/tcp, 0.0.0.0:9-2->80/tcp, " +
            "0.0.0.0:2-65536->80/tcp, 0.0.0.0:-1->80/tcp, 0.0.0.0:x->80/tcp, 0.0.0.0:80->"), [])
    }

    test("DockerClient parseLabels preserves equals signs and empty values") {
        expectEqual(DockerClient.parseLabels(
            "a=b,com.docker.compose.project=foo,com.docker.compose.project.working_dir=/tmp/x=y," +
            "com.docker.compose.service=db,token=a=b=c,empty="), [
                "a": "b", "com.docker.compose.project": "foo",
                "com.docker.compose.project.working_dir": "/tmp/x=y",
                "com.docker.compose.service": "db", "token": "a=b=c", "empty": "",
            ])
        expectEqual(DockerClient.parseLabels(""), [:])
        expectEqual(DockerClient.parseLabels("invalid,=ignored,a=first, a=last"), ["a": "last"])
        expectEqual(DockerClient.parseLabels("value= space = kept "), ["value": " space = kept "])
    }

    test("DockerClient splitArgs respects quotes and whitespace") {
        expectEqual(DockerClient.splitArgs(""), [])
        expectEqual(DockerClient.splitArgs(" \t\n "), [])
        expectEqual(DockerClient.splitArgs(" -f compose.yml\t--profile dev\n-p sample "),
                    ["-f", "compose.yml", "--profile", "dev", "-p", "sample"])
        expectEqual(DockerClient.splitArgs(#"-f "compose dev.yml" --env-file 'env files/dev.env' --project-name="my project""#),
                    ["-f", "compose dev.yml", "--env-file", "env files/dev.env", "--project-name=my project"])
        expectEqual(DockerClient.splitArgs(#"'' "" pre' middle 'post "it's fine" 'say "hello"'"#),
                    ["", "", "pre middle post", "it's fine", "say \"hello\""])
    }

    test("DockerClient splitArgs handles escapes without shell expansion") {
        expectEqual(DockerClient.splitArgs(#"-f compose\ dev.yml "a\"b" 'a\b' "a\b""#),
                    ["-f", "compose dev.yml", "a\"b", "a\\b", "a\\b"])
        expectEqual(DockerClient.splitArgs(#"--env-file "$HOME/dev.env" '$(touch ignored)'"#),
                    ["--env-file", "$HOME/dev.env", "$(touch ignored)"])
        expectEqual(DockerClient.splitArgs("-f 'unfinished name"), ["-f", "unfinished name"])
        expectEqual(DockerClient.splitArgs("trailing\\"), ["trailing\\"])
    }

    test("DockerClient group sorts projects and places standalone last") {
        let fixtures = [standaloneLine, composeLine, exitedLine, composeLine]
        let containers = fixtures.compactMap(DockerClient.parsePSLine)
        expectEqual(containers.count, fixtures.count)
        let groups = DockerClient.group(containers)
        expectEqual(groups.map { $0.project }, ["archive", "paper", nil])
        expectEqual(groups.map { $0.containers.map { $0.id } }, [
            ["old-id"],
            ["8a4f1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef",
             "8a4f1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"],
            ["redis-id"],
        ])
    }

    test("DockerClient group handles empty input and individual group types") {
        expect(DockerClient.group([]).isEmpty)
        let standalone = DockerContainer(id: "a", name: "a", image: "image", state: "running", status: "Up", ports: [])
        var compose = standalone
        compose.id = "b"
        compose.composeProject = "project"
        let standaloneGroups = DockerClient.group([standalone])
        expectEqual(standaloneGroups.count, 1)
        expectEqual(standaloneGroups.first?.project, nil)
        expectEqual(standaloneGroups.first?.containers, [standalone])
        let projectGroups = DockerClient.group([compose])
        expectEqual(projectGroups.count, 1)
        expectEqual(projectGroups.first?.project, "project")
        expectEqual(projectGroups.first?.containers, [compose])
    }

    test("DockerClient live availability probe (opt-in, Docker optional)") {
        guard ProcessInfo.processInfo.environment["KPORT_TEST_DOCKER_LIVE"] == "1" else { return }
        // Availability is an observation: either result is valid, including a missing CLI/daemon.
        _ = await DockerClient().isAvailable()
    }
}
