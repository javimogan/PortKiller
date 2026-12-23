import Foundation

/// One row of `ps` output.
struct RawProc: Equatable {
    let pid: Int32
    let ppid: Int32
    let cpu: Double
    let rssKB: Double
    /// Seconds since the process started, from `ps -o etime`.
    let elapsed: TimeInterval
    let command: String
}

/// A dev server / task shown in the menu: one root process plus every descendant it spawned.
struct ProcGroup: Identifiable, Equatable {
    let id: Int32          // root pid
    var label: String      // "Next.js", "Vite", "Postgres"…
    var icon: String       // SF Symbol, used when there is no app bundle
    var appBundle: String? // path to the owning .app, so we can show its real icon
    var command: String    // full command line of the root
    var cwd: String?       // working directory of the root
    var ports: [Int]
    var exposedPorts: Set<Int> = []  // the ones other devices on the network can reach
    var cpu: Double        // % summed over the whole tree
    var rssMB: Double      // resident memory summed over the whole tree
    var pids: [Int32]      // root first, then descendants
    var isProtected: Bool  // VS Code / Claude / this app: never in "kill all"
    var isDev: Bool        // matched a dev-tool pattern (vs. just holding a port)
    var startedAt: Date? = nil  // when the root process started

    var project: String? {
        guard let cwd, cwd != NSHomeDirectory(), cwd != "/" else { return nil }
        return (cwd as NSString).lastPathComponent
    }

    /// What the list shows unless asked for everything: dev tools, plus programs of your own that
    /// hold a port (a compiled server has no name to recognise). Not apps, not macOS, not the editor.
    var isMine: Bool {
        guard !isProtected else { return false }
        if isDev { return true }
        let path = command.lowercased()
        return appBundle == nil && !ProcGroup.systemPaths.contains(where: path.hasPrefix)
            && !path.contains(".app/") && !path.contains("/library/application support/")
    }
    private static let systemPaths = ["/system/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/library/", "/sbin/"]

    var childCount: Int { max(0, pids.count - 1) }

    /// Databases and caches speak their own protocol: opening them in a browser is an error page.
    var speaksHTTP: Bool { !ProcGroup.nonHTTPLabels.contains(label) }
    static let nonHTTPLabels: Set<String> = ["Postgres", "MySQL", "MongoDB", "Redis"]

    var uptime: TimeInterval? { startedAt.map { Date().timeIntervalSince($0) } }

    /// Running for more than a day: the kind of thing this app exists to find.
    var isStale: Bool { (uptime ?? 0) >= 24 * 3600 }
}

/// The ways of looking at the same scan. Raw values are what gets stored in preferences.
enum ListTab: String, CaseIterable, Identifiable {
    case processes, apps, ports, disk

    var id: String { rawValue }
    var title: String {
        switch self {
        case .processes: "Processes"
        case .apps: "Apps"
        case .ports: "Ports"
        case .disk: "Disk"
        }
    }
}

/// Every running copy of one tool: three Vite projects are one app with three instances.
struct AppEntry: Identifiable {
    let label: String
    let instances: [ProcGroup]

    var id: String { label }
    var cpu: Double { instances.reduce(0) { $0 + $1.cpu } }
    var rssMB: Double { instances.reduce(0) { $0 + $1.rssMB } }
    var ports: [Int] { Array(Set(instances.flatMap(\.ports))).sorted() }
    var exposedPorts: Set<Int> { instances.reduce(into: []) { $0.formUnion($1.exposedPorts) } }
    var killable: [ProcGroup] { instances.filter { !$0.isProtected } }
    var isProtected: Bool { killable.isEmpty }
}

/// One listening port and who holds it. Two processes can share a port, hence the group in the id.
struct PortEntry: Identifiable {
    let port: Int
    let group: ProcGroup

    var id: String { "\(port)-\(group.id)" }
    var isExposed: Bool { group.exposedPorts.contains(port) }
}

/// How a kill request ended, so the menu can say so instead of a row silently coming back.
enum KillFailure: Error, Equatable {
    case notPermitted   // EPERM: another user's process, or SIP-protected
    case stillRunning   // survived SIGTERM and SIGKILL

    var message: String {
        switch self {
        case .notPermitted: "not permitted"
        case .stillRunning: "still running"
        }
    }
}
