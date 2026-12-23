import Foundation
import os

let log = Logger(subsystem: "com.javimogan.portkiller", category: "scan")

enum Shell {
    /// Runs a tool and returns its stdout, or nil if it could not be launched or had to be
    /// stopped. A non-zero exit is not a failure: `lsof` exits 1 whenever it finds nothing.
    ///
    /// The timeout matters because `lsof` can block on an unresponsive network volume, and a scan
    /// that never returns would leave the menu stuck on its loading state.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 8) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            log.error("could not launch \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        watchdog.cancel()
        if task.terminationReason == .uncaughtSignal {
            log.error("\(path, privacy: .public) timed out after \(timeout)s")
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }
}

enum ScanError: LocalizedError {
    case toolFailed(String)

    var errorDescription: String? {
        switch self {
        case .toolFailed(let tool): "\(tool) didn't answer"
        }
    }
}

enum Scanner {

    // MARK: - Raw data

    /// `ps` for every process owned by the current user — root daemons can't be killed anyway.
    static func processes() throws -> [RawProc] {
        guard let out = Shell.run("/bin/ps", ["-Ao", "pid=,ppid=,uid=,pcpu=,rss=,etime=,command="]) else {
            throw ScanError.toolFailed("ps")
        }
        return parseProcesses(out, uid: getuid())
    }

    static func parseProcesses(_ out: String, uid: uid_t) -> [RawProc] {
        let uid = String(uid)
        return out.split(separator: "\n").compactMap { line in
            var fields: [Substring] = []
            var rest = Substring(line)
            for _ in 0..<6 {
                rest = rest.drop(while: { $0 == " " })
                guard let sp = rest.firstIndex(of: " ") else { return nil }
                fields.append(rest[..<sp])
                rest = rest[sp...]
            }
            let command = String(rest.drop(while: { $0 == " " }))
            guard fields[2] == uid,
                  let pid = Int32(fields[0]), let ppid = Int32(fields[1]),
                  let cpu = Double(fields[3]), let rss = Double(fields[4]),
                  !command.isEmpty else { return nil }
            return RawProc(pid: pid, ppid: ppid, cpu: cpu, rssKB: rss,
                           elapsed: parseElapsed(fields[5]) ?? 0, command: command)
        }
    }

    /// `ps -o etime`: `[[dd-]hh:]mm:ss`.
    static func parseElapsed<S: StringProtocol>(_ text: S) -> TimeInterval? {
        var days = 0.0
        var clock = Substring(text)
        if let dash = clock.firstIndex(of: "-") {
            guard let d = Double(clock[..<dash]) else { return nil }
            days = d
            clock = clock[clock.index(after: dash)...]
        }
        let parts = clock.split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let seconds = parts.reduce(0.0) { $0 * 60 + $1! }
        return days * 86_400 + seconds
    }

    /// Listening TCP ports per pid, and which of each pid's ports aren't bound to loopback only.
    static func listeningPorts() throws -> (byPid: [Int32: [Int]], exposed: [Int32: Set<Int>]) {
        guard let out = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn"]) else {
            throw ScanError.toolFailed("lsof")
        }
        return parseListeningPorts(out)
    }

    /// Exposure is per process: two processes can bind the same port number, one on localhost
    /// and one on every interface, and only the second is reachable from the network.
    static func parseListeningPorts(_ out: String) -> (byPid: [Int32: [Int]], exposed: [Int32: Set<Int>]) {
        var result: [Int32: Set<Int>] = [:]
        var exposed: [Int32: Set<Int>] = [:]
        var current: Int32?
        for line in out.split(separator: "\n") {
            switch line.first {
            case "p": current = Int32(line.dropFirst())
            case "n":
                guard let pid = current else { continue }
                let name = line.dropFirst()
                guard let colon = name.lastIndex(of: ":"),
                      let port = Int(name[name.index(after: colon)...]) else { continue }
                result[pid, default: []].insert(port)
                let host = name[..<colon]
                if !host.hasPrefix("127.") && host != "[::1]" { exposed[pid, default: []].insert(port) }
            default: continue
            }
        }
        return (result.mapValues { $0.sorted() }, exposed)
    }

    /// Working directory of the given pids, in one `lsof` call.
    static func workingDirs(for pids: [Int32]) -> [Int32: String] {
        guard !pids.isEmpty,
              let out = Shell.run("/usr/sbin/lsof",
                                  ["-a", "-d", "cwd", "-Fn", "-p", pids.map(String.init).joined(separator: ",")])
        else { return [:] }
        var result: [Int32: String] = [:]
        var current: Int32?
        for line in out.split(separator: "\n") {
            switch line.first {
            case "p": current = Int32(line.dropFirst())
            case "n": if let pid = current { result[pid] = String(line.dropFirst()) }
            default: continue
            }
        }
        return result
    }

    // MARK: - Classification

    /// What the patterns below are matched against: the command line with every path cut down to
    /// the part that names a tool. Matching the raw command line meant a project's own folder
    /// decided its label — anything under `~/Code/astro-site` was "Astro", even a Vite server —
    /// and a folder called `portkiller` or `my-mcp` made everything inside it protected.
    ///
    /// A path keeps what follows its last `node_modules/` (the package and its entry point), and
    /// otherwise only its last component (the executable or script). Lower-cased, with a trailing
    /// space so needles like `"tsc "` also match at the very end.
    static func normalized(_ command: String) -> String {
        command.lowercased()
            .split(separator: " ")
            .map { token -> Substring in
                guard token.contains("/") else { return token }
                if let modules = token.range(of: "node_modules/", options: .backwards) {
                    return token[modules.upperBound...]
                }
                return token.split(separator: "/").last ?? token
            }
            .joined(separator: " ") + " "
    }

    /// Apps whose whole tree is off limits for "kill all": the editor and Claude. Matched against
    /// the full command line, since what identifies them is the bundle they run from.
    private static let protectedBundles = [
        "visual studio code.app", "cursor.app", "windsurf.app", "/applications/claude.app",
        "/.claude/local/"
    ]

    /// Tools the editor and Claude run in the background, matched against the normalized command.
    private static let protectedTools = [
        "claude-code", "@anthropic-ai/claude", "mcp-server", "mcp_server", "mcp@", "-mcp",
        "language_server", "languageserver", "copilot", "tsserver", "figma_agent"
    ]

    /// Long-running apps that happen to hold a port but are not dev servers.
    private static let notDevPatterns = [
        "/system/", "/usr/libexec/", "/usr/sbin/", "/applications/spotify",
        "google chrome", "safari", "firefox", "arc.app", "slack.app",
        "dropbox", "controlcenter", "rapportd", "sharingd", "airplay", "steam"
    ]

    /// (needle in the normalized command, label, SF Symbol). First match wins, so order matters.
    static let rules: [(String, String, String)] = [
        ("next-server",       "Next.js",        "n.square.fill"),
        ("next/dist",         "Next.js",        "n.square.fill"),
        ("next dev",          "Next.js",        "n.square.fill"),
        ("next start",        "Next.js",        "n.square.fill"),
        ("nuxt",              "Nuxt",           "leaf.fill"),
        ("astro",             "Astro",          "sparkles"),
        ("remix",             "Remix",          "r.square.fill"),
        ("react-router",      "React Router",   "r.square.fill"),
        ("gatsby",            "Gatsby",         "g.square.fill"),
        ("storybook",         "Storybook",      "book.fill"),
        ("vitest",            "Vitest",         "checkmark.seal.fill"),
        ("jest",              "Jest",           "checkmark.seal.fill"),
        ("playwright",        "Playwright",     "theatermasks.fill"),
        ("cypress",           "Cypress",        "theatermasks.fill"),
        ("serverless",        "Serverless",     "cloud.fill"),
        ("vite",              "Vite",           "bolt.fill"),
        ("webpack",           "Webpack",        "shippingbox.fill"),
        ("rollup",            "Rollup",         "shippingbox.fill"),
        ("esbuild",           "esbuild",        "bolt.fill"),
        ("turbopack",         "Turbopack",      "bolt.fill"),
        ("turbo",             "Turborepo",      "bolt.fill"),
        ("nodemon",           "nodemon",        "arrow.triangle.2.circlepath"),
        ("tsc ",              "tsc --watch",    "arrow.triangle.2.circlepath"),
        ("tailwindcss",       "Tailwind",       "wind"),
        ("expo",             "Expo",            "iphone"),
        ("react-native",      "React Native",   "iphone"),
        ("metro",             "Metro",          "iphone"),
        ("wrangler",          "Wrangler",       "cloud.fill"),
        ("cloudflared",       "Cloudflare",     "cloud.fill"),
        ("ngrok",             "ngrok",          "cloud.fill"),
        ("firebase",          "Firebase",       "flame.fill"),
        ("supabase",          "Supabase",       "bolt.horizontal.fill"),
        ("sanity",            "Sanity",         "square.stack.3d.up.fill"),
        ("prisma",            "Prisma",         "cylinder.split.1x2.fill"),
        ("drizzle",           "Drizzle",        "cylinder.split.1x2.fill"),
        ("http-server",       "http-server",    "globe"),
        ("browser-sync",      "BrowserSync",    "globe"),
        ("http.server",       "Python http",    "globe"),
        ("uvicorn",           "Uvicorn",        "globe"),
        ("gunicorn",          "Gunicorn",       "globe"),
        ("manage.py runserver", "Django",       "globe"),
        ("flask",             "Flask",          "globe"),
        ("fastapi",           "FastAPI",        "globe"),
        ("rails",             "Rails",          "globe"),
        ("puma",              "Puma",           "globe"),
        ("jekyll",            "Jekyll",         "globe"),
        ("php -s",            "PHP server",     "globe"),
        ("artisan serve",     "Laravel",        "globe"),
        ("air ",              "air (Go)",       "arrow.triangle.2.circlepath"),
        ("cargo watch",       "cargo watch",    "arrow.triangle.2.circlepath"),
        ("postgres",          "Postgres",       "cylinder.fill"),
        ("mysqld",            "MySQL",          "cylinder.fill"),
        ("mongod",            "MongoDB",        "cylinder.fill"),
        ("redis-server",      "Redis",          "cylinder.fill"),
        ("com.docker",        "Docker",         "shippingbox.fill"),
        ("colima",            "Colima",         "shippingbox.fill"),
        ("ollama",            "Ollama",         "brain"),
        ("adb ",              "Android adb",    "candybarphone"),
        ("gradle",            "Gradle",         "hammer.fill"),
        ("npm run",           "npm",            "terminal.fill"),
        ("pnpm",              "pnpm",           "terminal.fill"),
        ("yarn",              "yarn",           "terminal.fill"),
        ("bun ",              "Bun",            "terminal.fill"),
        ("deno ",             "Deno",           "terminal.fill"),
        ("ts-node",           "ts-node",        "terminal.fill"),
        ("tsx ",              "tsx",            "terminal.fill"),
    ]

    /// Shells and wrappers repeat the whole command line in their own args, so they match dev
    /// patterns by accident. Never let one anchor a group.
    private static let shellNames: Set<String> = [
        "zsh", "bash", "sh", "dash", "fish", "csh", "tcsh",
        "login", "tmux", "screen", "ssh", "sudo", "env", "xargs"
    ]

    /// Same problem as shells: a compile job names half the project in its include paths, so an
    /// iOS build would otherwise show up as one "React Native" row per file being compiled.
    private static let compilerNames: Set<String> = [
        "clang", "clang++", "cc", "c++", "gcc", "g++", "ld", "swiftc", "swift-frontend", "rustc"
    ]

    private static let runtimeNames: Set<String> = [
        "node", "bun", "deno", "ruby", "php", "java", "go", "cargo", "dotnet", "elixir", "erl"
    ]

    private static func isShell(_ command: String) -> Bool {
        let exe = exeName(command)
        return shellNames.contains(exe) || compilerNames.contains(exe)
    }

    /// Index of the first matching rule — i.e. how specific the match is. Lower wins.
    static func ruleIndex(_ command: String) -> Int? {
        // Metro, Next and webpack all farm work out to jest-worker: that doesn't make them Jest.
        let c = normalized(command).replacingOccurrences(of: "jest-worker", with: "")
        if isShell(command) || notDevPatterns.contains(where: command.lowercased().contains) { return nil }
        return rules.firstIndex { c.contains($0.0) }
    }

    static func classify(_ command: String) -> (isDev: Bool, label: String, icon: String) {
        if isShell(command) { return (false, exeName(command), "terminal") }
        if notDevPatterns.contains(where: command.lowercased().contains) {
            return (false, exeName(command), "app.dashed")
        }
        if let index = ruleIndex(command) {
            return (true, rules[index].1, rules[index].2)
        }
        // Bare runtimes still count as dev work even without a matching framework. Match on the
        // executable name, not a substring: "/go" would otherwise swallow "/Google Chrome".
        let exe = exeName(command).lowercased()
        if runtimeNames.contains(exe) || exe.hasPrefix("python") || exe.hasPrefix("node") {
            return (true, exeName(command), "terminal.fill")
        }
        return (false, exeName(command), "app.dashed")
    }

    static func exeName(_ command: String) -> String {
        let exe = command.split(separator: " ").first.map(String.init) ?? command
        return (exe as NSString).lastPathComponent
    }

    static func isProtected(_ command: String) -> Bool {
        let full = command.lowercased()
        if protectedBundles.contains(where: full.contains) { return true }
        let exe = exeName(command).lowercased()
        if exe == "portkiller" || exe == "electron" { return true }
        let tools = normalized(command)
        return protectedTools.contains(where: tools.contains)
    }

    /// The .app this pid runs from, if any, so the row can show the real system icon.
    /// Uses the real executable path rather than the command line: an argument may well mention
    /// some other bundle, and a helper nested inside an app resolves to the app you recognise.
    private static func appBundle(for pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        guard let match = path.range(of: ".app/") else { return nil }
        let bundle = String(path[path.startIndex..<match.lowerBound]) + ".app"
        return FileManager.default.fileExists(atPath: bundle) ? bundle : nil
    }

    /// "Visual Studio Code" — better than the executable name, which is often a helper.
    private static func bundleName(_ bundle: String) -> String {
        (bundle as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
    }

    // MARK: - Grouping

    /// Build the list shown in the menu: dev trees first, then anything else holding a port.
    static func scan() throws -> [ProcGroup] {
        if Demo.isEnabled { return Demo.groups }
        let rows = try processes()
        let (ports, exposed) = try listeningPorts()
        var groups = group(rows: rows, ports: ports, exposed: exposed,
                           ownPid: ProcessInfo.processInfo.processIdentifier,
                           appBundle: appBundle(for:))
        // Only the roots need a cwd, so one lsof call covers the whole list.
        let dirs = workingDirs(for: groups.map(\.id))
        for index in groups.indices { groups[index].cwd = dirs[groups[index].id] }
        // Sorted again now that the folders are known: they are the tie-break between instances.
        return ordered(groups)
    }

    /// The pure part of a scan, so it can be tested against fixed `ps` and `lsof` output.
    static func group(rows: [RawProc],
                      ports: [Int32: [Int]],
                      exposed: [Int32: Set<Int>],
                      ownPid: Int32,
                      now: Date = Date(),
                      appBundle: (Int32) -> String? = { _ in nil }) -> [ProcGroup] {
        var byPid: [Int32: RawProc] = [:]
        for row in rows { byPid[row.pid] = row }
        var children: [Int32: [Int32]] = [:]
        for row in rows { children[row.ppid, default: []].append(row.pid) }

        var ownAncestors: Set<Int32> = []
        var walk = ownPid
        while let row = byPid[walk], row.ppid > 1 { ownAncestors.insert(row.ppid); walk = row.ppid }

        // A process is interesting if it looks like a dev tool or is listening on a port.
        var dev: Set<Int32> = []
        var interesting: Set<Int32> = []
        for row in rows {
            let isDev = classify(row.command).isDev
            if isDev { dev.insert(row.pid) }
            if isDev || ports[row.pid] != nil { interesting.insert(row.pid) }
        }

        // Roll each interesting process up to its topmost dev ancestor, whatever sits in between:
        // `pnpm dev` -> `sh -c` -> `next-server` collapses into a single entry. An app holding a
        // port only claims what it spawned directly, and once the chain has left that direct line
        // nothing climbs past an editor or Claude: a server in VS Code's terminal is its own entry.
        func root(of pid: Int32) -> Int32 {
            var top = pid
            var current = pid
            var direct = true
            var seen: Set<Int32> = [pid]
            while let row = byPid[current], row.ppid > 1, let parent = byPid[row.ppid],
                  seen.insert(parent.pid).inserted {
                let protected = isProtected(parent.command)
                if !direct && protected { break }
                if (dev.contains(parent.pid) && !protected) || (direct && interesting.contains(parent.pid)) {
                    top = parent.pid
                }
                direct = direct && interesting.contains(parent.pid)
                current = parent.pid
            }
            return top
        }
        let roots = Set(interesting.map(root(of:)))

        // Stops at other roots: a process belongs to one row, or its CPU, memory and ports count
        // twice and killing the outer row takes down an entry still listed on its own.
        func descendants(of pid: Int32) -> [Int32] {
            var out: [Int32] = []
            var stack = (children[pid] ?? []).filter { !roots.contains($0) }
            while let next = stack.popLast() {
                out.append(next)
                stack.append(contentsOf: (children[next] ?? []).filter { !roots.contains($0) })
            }
            return out
        }

        var groups: [ProcGroup] = []
        for rootPid in roots {
            guard let row = byPid[rootPid] else { continue }
            let tree = [rootPid] + descendants(of: rootPid)
            let members = tree.compactMap { byPid[$0] }
            // `pnpm dev` spawns `next-server`: label the group by its most specific member. Only
            // for real dev roots — an editor's tree contains every framework its extensions touch.
            var info = classify(row.command)
            if info.isDev, let best = members
                .filter({ !isProtected($0.command) })
                .compactMap({ ruleIndex($0.command) })
                .min() {
                info = (true, rules[best].1, rules[best].2)
            }
            let protected = isProtected(row.command)
                || tree.contains(ownPid) || ownAncestors.contains(rootPid) || rootPid == ownPid

            // A plain app (Spotify, the editor) is better named and drawn by its bundle; a dev
            // tool launched from inside one (VS Code's terminal) keeps its own name and symbol.
            let bundle = appBundle(rootPid)
            if let bundle, !info.isDev {
                info.label = bundleName(bundle)
            }

            let treePorts = Set(tree.flatMap { ports[$0] ?? [] })
            let treeExposed = tree.reduce(into: Set<Int>()) { $0.formUnion(exposed[$1] ?? []) }

            groups.append(ProcGroup(
                id: rootPid,
                label: info.label,
                icon: info.icon,
                appBundle: info.isDev ? nil : bundle,
                command: row.command,
                cwd: nil,
                ports: treePorts.sorted(),
                exposedPorts: treeExposed,
                cpu: members.reduce(0) { $0 + $1.cpu },
                rssMB: members.reduce(0) { $0 + $1.rssKB } / 1024,
                pids: tree,
                isProtected: protected,
                isDev: info.isDev,
                startedAt: now.addingTimeInterval(-row.elapsed)
            ))
        }

        return ordered(groups)
    }

    /// A stable order: CPU changes on every refresh, and rows that swap places every few seconds
    /// can't be clicked. Same tool together, then by project folder, then by pid.
    static func ordered(_ groups: [ProcGroup]) -> [ProcGroup] {
        groups.sorted {
            if $0.isDev != $1.isDev { return $0.isDev }
            if $0.label != $1.label { return $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            if ($0.cwd ?? "") != ($1.cwd ?? "") { return ($0.cwd ?? "") < ($1.cwd ?? "") }
            return $0.id < $1.id
        }
    }

    // MARK: - Killing

    /// When the process started, from the kernel: a pid plus its start time names one process,
    /// whereas a bare pid may have been handed to something else by the time we come back to it.
    static func startTime(of pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    /// SIGTERM the whole tree (deepest first), then SIGKILL whatever is still the same process
    /// 2.5s later. `force` skips straight to SIGKILL.
    ///
    /// Returns `.notPermitted` when the root itself refused the signal; anything else is judged
    /// later, by whether the root is still there on the next scans.
    @discardableResult
    static func kill(pids: [Int32], force: Bool = false) -> KillFailure? {
        // Demo pids are made up, and a made-up pid can belong to a real process.
        guard !Demo.isEnabled else { return nil }
        let ordered = Array(pids.reversed())
        let identities = ordered.map { ($0, startTime(of: $0)) }
        var rootRefused = false
        for pid in ordered where Darwin.kill(pid, force ? SIGKILL : SIGTERM) != 0 {
            if errno == EPERM && pid == pids.first { rootRefused = true }
        }
        if rootRefused {
            log.error("kill \(pids.first ?? 0): not permitted")
            return .notPermitted
        }
        guard !force else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
            for (pid, started) in identities where started != nil && startTime(of: pid) == started {
                Darwin.kill(pid, SIGKILL)
            }
        }
        return nil
    }
}
