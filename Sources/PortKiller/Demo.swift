import Foundation

/// `PORTKILLER_DEMO=1` swaps the real scan for a fixed, good-looking list. It exists so the
/// README screenshot shows a believable workday instead of whatever happens to run on the
/// machine taking it — and so nobody's real processes end up in a public image.
enum Demo {
    static let isEnabled = ProcessInfo.processInfo.environment["PORTKILLER_DEMO"] == "1"

    static let system = SystemUsage(cpuPercent: 47, ramUsedMB: 19_250, ramPercent: 59)

    static let groups: [ProcGroup] = [
        group(pid: 90_001, label: "Next.js", icon: "n.square.fill", project: "acme-storefront",
              ports: [3000], cpu: 34.2, ram: 1_180, children: 4,
              command: "node /Users/you/Code/acme-storefront/node_modules/.bin/next dev --turbo"),
        group(pid: 90_002, label: "Vite", icon: "bolt.fill", project: "acme-design-system",
              ports: [5173], exposed: [5173], cpu: 12.6, ram: 618, children: 2,
              command: "node /Users/you/Code/acme-design-system/node_modules/.bin/vite --host"),
        group(pid: 90_007, label: "Vite", icon: "bolt.fill", project: "acme-admin",
              ports: [5174], cpu: 6.3, ram: 344, children: 2,
              command: "node /Users/you/Code/acme-admin/node_modules/.bin/vite --port 5174"),
        group(pid: 90_003, label: "Storybook", icon: "book.fill", project: "acme-design-system",
              ports: [6006], cpu: 4.1, ram: 402, children: 1,
              command: "node /Users/you/Code/acme-design-system/node_modules/.bin/storybook dev -p 6006", hours: 52),
        group(pid: 90_004, label: "Supabase", icon: "bolt.horizontal.fill", project: "acme-storefront",
              ports: [54321, 54322], cpu: 2.3, ram: 286, children: 3,
              command: "supabase start --workdir /Users/you/Code/acme-storefront"),
        group(pid: 90_005, label: "tsc --watch", icon: "arrow.triangle.2.circlepath", project: "acme-storefront",
              ports: [], cpu: 1.4, ram: 142, children: 0,
              command: "node /Users/you/Code/acme-storefront/node_modules/.bin/tsc --watch --noEmit"),
        group(pid: 90_006, label: "Postgres", icon: "cylinder.fill", project: nil,
              ports: [5432], cpu: 0.8, ram: 190, children: 0,
              command: "/opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16", hours: 140),
        // Not a dev tool: only the Ports tab and "Show all" list it.
        group(pid: 90_008, label: "ControlCenter", icon: "app.dashed", project: nil,
              ports: [5000, 7000], exposed: [5000, 7000], cpu: 0.1, ram: 41, children: 0,
              command: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
              appBundle: "/System/Library/CoreServices/ControlCenter.app", isDev: false),
    ]

    static let volume: (free: Int64, total: Int64) = (38_400_000_000, 494_380_000_000)

    static let diskItems: [DiskItem] = [
        disk(.modules, "acme-legacy", "node_modules", 1_840, days: 212, recommended: true),
        disk(.modules, "acme-landing", "node_modules", 960, days: 74, recommended: true),
        disk(.modules, "acme-storefront", "node_modules", 1_420, days: 0, busy: "Project is running"),
        disk(.builds, "acme-legacy", ".next", 730, days: 212, recommended: true),
        disk(.xcode, "AcmeApp", "Derived data", 9_600, days: 3, recommended: true),
        disk(.simulators, "iPhone 18 Pro", "iOS 27.0 · resets it, keeps the simulator", 6_200, days: 9,
             warning: "Apps and data inside reset simulators are lost"),
        disk(.android, "Gradle caches", "Downloaded again by the next build", 7_900, days: 12, recommended: true),
        disk(.packages, "npm", "~/.npm/_cacache", 2_300, days: 0, recommended: true),
        disk(.docker, "Build cache", "Back with the next docker build", 4_100, days: nil, recommended: true),
    ]

    private static func disk(_ category: DiskCategory, _ name: String, _ detail: String, _ megabytes: Int64,
                             days: Double?, warning: String? = nil, recommended: Bool = false,
                             busy: String? = nil) -> DiskItem {
        DiskItem(id: "demo:\(category.rawValue):\(name)", category: category, name: name, detail: detail,
                 action: .remove([]), bytes: megabytes * 1_000_000,
                 lastUsed: days.map { Date().addingTimeInterval(-$0 * 86_400 - 60) },
                 warning: warning, recommended: recommended, busy: busy)
    }

    private static func group(pid: Int32, label: String, icon: String, project: String?,
                              ports: [Int], exposed: Set<Int> = [], cpu: Double, ram: Double,
                              children: Int, command: String, appBundle: String? = nil,
                              isDev: Bool = true, hours: Double = 2) -> ProcGroup {
        ProcGroup(
            id: pid,
            label: label,
            icon: icon,
            appBundle: appBundle,
            command: command,
            cwd: project.map { "/Users/you/Code/\($0)" },
            ports: ports,
            exposedPorts: exposed,
            cpu: cpu,
            rssMB: ram,
            pids: Array(pid...(pid + Int32(children))),
            isProtected: false,
            isDev: isDev,
            startedAt: Date().addingTimeInterval(-hours * 3600)
        )
    }
}
