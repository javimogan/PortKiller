import Foundation
import Testing
@testable import PortKiller

// MARK: - Parsing

@Suite struct ParsingTests {
    @Test func elapsedFormats() {
        #expect(Scanner.parseElapsed("00:07") == 7)
        #expect(Scanner.parseElapsed("12:34") == TimeInterval(754))
        #expect(Scanner.parseElapsed("03:59:43") == TimeInterval(14_383))
        #expect(Scanner.parseElapsed("01-18:14:39") == TimeInterval(152_079))
        #expect(Scanner.parseElapsed("garbage") == nil)
        #expect(Scanner.parseElapsed("1:2:3:4") == nil)
    }

    @Test func psRowsKeepOnlyTheUserAndTheWholeCommand() {
        let out = """
              501     1   501   0.0   1024    01-02:00:00 /bin/sh /path with spaces/run --flag
            22781 22706   501  12.5 204800       03:44:43 node /x/node_modules/.bin/expo start --port 8081
              100     1     0   0.0    512          00:10 /usr/sbin/rootd
            """
        let rows = Scanner.parseProcesses(out, uid: 501)
        #expect(rows.count == 2)
        #expect(rows[0].command == "/bin/sh /path with spaces/run --flag")
        #expect(rows[0].elapsed == 86_400 + 2 * 3600)
        #expect(rows[1].pid == 22781 && rows[1].ppid == 22706)
        #expect(rows[1].cpu == 12.5 && rows[1].rssKB == 204_800)
    }

    @Test func listeningPortsTrackExposurePerProcess() {
        // Same port twice: one process on loopback, another on every interface.
        let out = """
            p100
            n127.0.0.1:3000
            n[::1]:3000
            p200
            n*:3000
            n192.168.1.5:5173
            p300
            n[::1]:5432
            """
        let (byPid, exposed) = Scanner.parseListeningPorts(out)
        #expect(byPid[100] == [3000])
        #expect(byPid[200] == [3000, 5173])
        #expect(byPid[300] == [5432])
        #expect(exposed[100] == nil)
        #expect(exposed[200] == [3000, 5173])
        #expect(exposed[300] == nil)
    }
}

// MARK: - Classification

@Suite struct ClassificationTests {
    private func label(_ command: String) -> String? {
        let info = Scanner.classify(command)
        return info.isDev ? info.label : nil
    }

    @Test func toolsAreRecognised() {
        #expect(label("node /Users/me/shop/node_modules/.bin/next dev") == "Next.js")
        #expect(label("next-server (v14.2.3)") == "Next.js")
        #expect(label("node /Users/me/shop/node_modules/next/dist/server/lib/start-server.js") == "Next.js")
        #expect(label("node /Users/me/site/node_modules/.bin/vite --port 5174") == "Vite")
        #expect(label("/opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16") == "Postgres")
        #expect(label("python manage.py runserver") == "Django")
        #expect(label("/Applications/Docker.app/Contents/MacOS/com.docker.backend") == "Docker")
        #expect(label("node /x/node_modules/.bin/tsc --watch") == "tsc --watch")
        #expect(label("node /x/node_modules/.bin/tsc") == "tsc --watch")
        #expect(label("/opt/homebrew/bin/node server.js") == "node")
    }

    /// The project's folder used to decide the label: a Vite server inside `astro-site` was "Astro".
    @Test func folderNamesDoNotDecideTheLabel() {
        #expect(label("node /Users/me/astro-site/node_modules/.bin/vite") == "Vite")
        #expect(label("node /Users/me/rails-api/node_modules/.bin/vite") == "Vite")
        #expect(label("/Users/me/ReactNative/ios/Pods/FirebaseCrashlytics/upload-symbols --build-phase") == nil)
    }

    @Test func jestWorkersDoNotMakeEverythingJest() {
        #expect(label("node /x/node_modules/jest-worker/build/workers/processChild.js") == "node")
    }

    @Test func shellsAndCompilersNeverAnchor() {
        #expect(label("/bin/zsh -c npm run dev") == nil)
        #expect(label("/usr/bin/clang -I/x/node_modules/react-native/include foo.c") == nil)
    }

    @Test func protection() {
        #expect(Scanner.isProtected("/Applications/Visual Studio Code.app/Contents/MacOS/Electron"))
        #expect(Scanner.isProtected("node /Users/me/.npm/_npx/abc/node_modules/@anthropic-ai/claude-code/cli.js"))
        #expect(Scanner.isProtected("node /Users/me/.npm/_npx/x/node_modules/github-mcp-server/dist/index.js"))
        #expect(Scanner.isProtected("/Applications/PortKiller.app/Contents/MacOS/PortKiller"))
        // A project that merely sits in a folder with one of those names is still yours to kill.
        #expect(!Scanner.isProtected("node /Users/me/portkiller-site/node_modules/.bin/vite"))
        #expect(!Scanner.isProtected("node /Users/me/my-mcp/node_modules/.bin/next dev"))
    }

    @Test func normalizationKeepsToolNames() {
        #expect(Scanner.normalized("node /a/b/node_modules/.bin/vite --host") == "node .bin/vite --host ")
        #expect(Scanner.normalized("/usr/local/bin/redis-server *:6379") == "redis-server *:6379 ")
    }
}

// MARK: - Grouping

@Suite struct GroupingTests {
    private func row(_ pid: Int32, _ ppid: Int32, _ command: String,
                     cpu: Double = 1, rssKB: Double = 1024, elapsed: TimeInterval = 60) -> RawProc {
        RawProc(pid: pid, ppid: ppid, cpu: cpu, rssKB: rssKB, elapsed: elapsed, command: command)
    }

    @Test func wrapperChainCollapsesIntoOneRowNamedByItsMostSpecificMember() {
        let rows = [
            row(10, 1, "npm run dev", elapsed: 7200),
            row(11, 10, "/bin/sh -c next dev"),
            row(12, 11, "node /p/node_modules/.bin/next dev"),
            row(13, 12, "next-server (v15.0.0)", cpu: 20, rssKB: 512_000),
        ]
        let now = Date()
        let groups = Scanner.group(rows: rows, ports: [13: [3000]], exposed: [:], ownPid: 999, now: now)
        #expect(groups.count == 1)
        let group = groups[0]
        #expect(group.id == 10)
        #expect(group.label == "Next.js")
        #expect(group.ports == [3000])
        #expect(Set(group.pids) == [10, 11, 12, 13])
        #expect(abs(group.cpu - 23) < 0.001)
        #expect(group.startedAt == now.addingTimeInterval(-7200))
    }

    @Test func eachProcessCountsInOneRowOnly() {
        // Two servers under one launcher that isn't a dev tool: two rows, nothing counted twice.
        let rows = [
            row(20, 1, "/bin/bash ./scripts/dev.sh"),
            row(21, 20, "node /a/node_modules/.bin/vite"),
            row(22, 20, "node /b/node_modules/.bin/storybook dev"),
            row(23, 22, "node /b/node_modules/esbuild/bin/esbuild --service"),
        ]
        let groups = Scanner.group(rows: rows, ports: [21: [5173], 22: [6006]], exposed: [:], ownPid: 999)
        let pids = groups.flatMap(\.pids)
        #expect(pids.count == Set(pids).count)
        #expect(Set(groups.map(\.label)) == ["Vite", "Storybook"])
    }

    @Test func exposureFollowsTheProcessThatBoundThePort() {
        let rows = [
            row(30, 1, "node /a/node_modules/.bin/vite"),
            row(31, 1, "node /b/node_modules/.bin/vite --host"),
        ]
        let groups = Scanner.group(rows: rows,
                                   ports: [30: [3000], 31: [3000]],
                                   exposed: [31: [3000]],
                                   ownPid: 999)
        #expect(groups.first { $0.id == 30 }?.exposedPorts == [])
        #expect(groups.first { $0.id == 31 }?.exposedPorts == [3000])
    }

    @Test func serverInEditorTerminalIsItsOwnUnprotectedRow() {
        let rows = [
            row(40, 1, "/Applications/Visual Studio Code.app/Contents/MacOS/Electron"),
            row(41, 40, "/bin/zsh -il"),
            row(42, 41, "node /p/node_modules/.bin/vite"),
        ]
        let groups = Scanner.group(rows: rows, ports: [40: [9000], 42: [5173]], exposed: [:], ownPid: 999)
        let vite = groups.first { $0.label == "Vite" }
        #expect(vite?.id == 42)
        #expect(vite?.isProtected == false)
        #expect(groups.first { $0.id == 40 }?.isProtected == true)
    }

    @Test func orderIsStableWhateverTheCPU() {
        let make = { (cpuA: Double, cpuB: Double) in
            Scanner.group(rows: [
                self.row(50, 1, "node /a/node_modules/.bin/vite", cpu: cpuA),
                self.row(51, 1, "node /b/node_modules/.bin/astro dev", cpu: cpuB),
            ], ports: [50: [5173], 51: [4321]], exposed: [:], ownPid: 999).map(\.id)
        }
        #expect(make(90, 1) == make(1, 90))
    }

    @Test func ownProcessIsProtected() {
        let rows = [
            row(60, 1, "/bin/zsh"),
            row(61, 60, "/Users/me/Code/tool/.build/debug/PortKiller"),
        ]
        let groups = Scanner.group(rows: rows, ports: [61: [8123]], exposed: [:], ownPid: 61)
        #expect(groups.allSatisfy { $0.isProtected })
    }
}

// MARK: - Formatting

@Suite struct FormattingTests {
    @Test func shortDurations() {
        #expect(shortDuration(30) == "<1m")
        #expect(shortDuration(5 * 60) == "5m")
        #expect(shortDuration(5 * 3600) == "5h")
        #expect(shortDuration(3 * 86_400 + 5) == "3d")
    }

    @Test func memorySizes() {
        #expect(memorySize(512) == "512 MB")
        #expect(memorySize(1536) == "1.5 GB")
    }
}
