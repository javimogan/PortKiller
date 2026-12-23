import Darwin
import Foundation

// MARK: - Model

/// What the Disk tab groups things by.
enum DiskCategory: String, CaseIterable, Identifiable {
    case modules, builds, xcode, simulators, android, packages, docker, apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .modules: "node_modules"
        case .builds: "Build output"
        case .xcode: "Xcode"
        case .simulators: "iOS simulators"
        case .android: "Android and Gradle"
        case .packages: "Package caches"
        case .docker: "Docker"
        case .apps: "App caches"
        }
    }

    var blurb: String {
        switch self {
        case .modules: "Back with an install in each project"
        case .builds: "Back with the next build"
        case .xcode: "Derived data, device support, archives"
        case .simulators: "Simulator contents and iOS versions"
        case .android: "Gradle caches, emulators, system images"
        case .packages: "npm, CocoaPods, Homebrew… downloaded again when needed"
        case .docker: "Build cache and unused images, never volumes"
        case .apps: "Apps rebuild these as you use them"
        }
    }

    var icon: String {
        switch self {
        case .modules: "shippingbox.fill"
        case .builds: "hammer.fill"
        case .xcode: "wrench.and.screwdriver.fill"
        case .simulators: "iphone"
        case .android: "candybarphone"
        case .packages: "archivebox.fill"
        case .docker: "cube.box.fill"
        case .apps: "app.dashed"
        }
    }
}

/// One thing that can be deleted on its own.
struct DiskItem: Identifiable, Equatable {
    enum Action: Equatable {
        case remove([String])
        case eraseSimulator(String)
        case deleteSimulator(String)
        case deleteRuntime(String)
        case docker([String])
    }

    /// What must not be running while the item is deleted, besides anything using its own files.
    enum Owner: Equatable {
        case none, xcode, gradle
        case project(String)
        case emulator(String)
    }

    let id: String
    let category: DiskCategory
    let name: String
    let detail: String
    let action: Action
    var bytes: Int64 = 0
    var lastUsed: Date? = nil
    var owner = Owner.none
    /// Set when deleting costs more than time: what you'd lose.
    var warning: String? = nil
    /// Ticked when the scan finds it.
    var recommended = false
    /// Why it can't be deleted right now.
    var busy: String? = nil

    var paths: [String] {
        if case .remove(let paths) = action { return paths }
        return []
    }
}

/// The processes that decide whether something on disk is in use.
struct RunningWork {
    let commands: [String]
    let folders: [String]

    static func current() throws -> RunningWork {
        let rows = try Scanner.processes()
        let dev = rows.filter { Scanner.classify($0.command).isDev }.map(\.pid)
        return RunningWork(commands: rows.map(\.command),
                           folders: Array(Scanner.workingDirs(for: dev).values))
    }

    func uses(_ path: String) -> Bool {
        commands.contains { $0.contains(path + "/") } || folders.contains { Self.isInside($0, path) }
    }

    func reasonToKeep(_ item: DiskItem) -> String? {
        switch item.owner {
        case .none: break
        case .xcode:
            if commands.contains(where: {
                $0.hasSuffix("/Contents/MacOS/Xcode") || $0.contains("/Contents/MacOS/Xcode ")
                    || Scanner.exeName($0) == "xcodebuild"
            }) { return "Xcode is open" }
        case .gradle:
            if commands.contains(where: { $0.contains("org.gradle.") }) { return "Gradle is running" }
        case .project(let root):
            if folders.contains(where: { Self.isInside($0, root) }) { return "Project is running" }
        case .emulator(let name):
            if commands.contains(where: { ($0 + " ").contains("-avd \(name) ") || ($0 + " ").contains("@\(name) ") }) {
                return "Emulator is running"
            }
        }
        return item.paths.contains(where: uses) ? "In use right now" : nil
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder + "/")
    }
}

// MARK: - Finding

enum DiskScanner {
    enum Event {
        case total(Int)
        case measured(DiskItem)
    }

    /// Below this a row is noise.
    static let minimumBytes: Int64 = 5_000_000
    /// A project untouched for this long gets its dependencies and builds ticked.
    static let staleAfter: TimeInterval = 30 * 86_400

    static let home = NSHomeDirectory()

    /// Finds everything first, which is quick, then measures it, which is not. Items arrive as
    /// they are measured. Only reads.
    static func scan() -> AsyncStream<Event> {
        AsyncStream { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let work = try? RunningWork.current()
                let items = candidates(work: work)
                continuation.yield(.total(items.count))
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 6
                queue.qualityOfService = .userInitiated
                for item in items {
                    queue.addOperation {
                        var item = item
                        if !item.paths.isEmpty {
                            item.bytes = item.paths.reduce(0) { $0 + allocatedSize($1) }
                        }
                        item.busy = item.busy ?? work?.reasonToKeep(item)
                        continuation.yield(.measured(item))
                    }
                }
                queue.waitUntilAllOperationsAreFinished()
                continuation.finish()
            }
        }
    }

    private static func candidates(work: RunningWork?) -> [DiskItem] {
        projects(under: home) + xcode() + simulators() + android() + packages(work: work) + appCaches() + docker()
    }

    /// What deleting a folder gives back: blocks on disk, not file lengths. A file with hard links
    /// elsewhere (pnpm's store) frees nothing until the last link goes, so it only counts once
    /// every link has been seen in here.
    static func allocatedSize(_ path: String) -> Int64 {
        guard let root = strdup(path) else { return 0 }
        defer { free(root) }
        var argv: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(tree) }
        var total: Int64 = 0
        var links: [UInt64: Int] = [:]
        while let entry = fts_read(tree) {
            let kind = Int32(entry.pointee.fts_info)
            guard kind == FTS_F || kind == FTS_D || kind == FTS_SL, let info = entry.pointee.fts_statp else { continue }
            let count = Int(info.pointee.st_nlink)
            if kind == FTS_F && count > 1 {
                let seen = links[info.pointee.st_ino, default: 0] + 1
                links[info.pointee.st_ino] = seen
                if seen < count { continue }
            }
            total += Int64(info.pointee.st_blocks) * 512
        }
        return total
    }

    /// Names in a folder, without following links. Hidden entries included.
    static func list(_ path: String) -> (files: Set<String>, dirs: Set<String>) {
        guard let dir = opendir(path) else { return ([], []) }
        defer { closedir(dir) }
        var files: Set<String> = []
        var dirs: Set<String> = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if entry.pointee.d_type == DT_DIR { dirs.insert(name) } else if entry.pointee.d_type == DT_REG { files.insert(name) }
        }
        return (files, dirs)
    }

    static func modified(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
    }

    private static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    private static func short(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Projects

    private static let lockfiles: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb", "npm-shrinkwrap.json"
    ]
    private static let manifests: Set<String> = [
        "package.json", "Cargo.toml", "Package.swift", "Podfile", "build.gradle", "build.gradle.kts"
    ]
    private static let webOutput: Set<String> = [
        ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".angular"
    ]
    /// Not projects, and mostly folders macOS asks permission for one by one.
    private static let skippedAtHome: Set<String> = ["Library", "Music", "Movies", "Pictures", "Applications", "Public"]
    private static let neverEntered: Set<String> = ["node_modules", "Pods", "target", "build", "dist", "DerivedData"]

    /// Every project below a folder. Something only counts next to the file that can recreate it:
    /// `node_modules` needs its `package.json`, `target` its `Cargo.toml`.
    static func projects(under base: String, now: Date = Date()) -> [DiskItem] {
        var out: [DiskItem] = []

        func visit(_ dir: String, depth: Int, root: String?, locked: Bool) {
            let (files, dirs) = list(dir)
            var root = root
            var locked = locked
            if depth > 0 {
                if dirs.contains(".git") || files.contains(".git") {
                    root = dir
                    locked = false
                } else if root == nil, !manifests.isDisjoint(with: files) {
                    root = dir
                }
                locked = locked || !lockfiles.isDisjoint(with: files)

                if let root {
                    let touched = lastTouched(dir: dir, root: root, files: files)
                    let stale = touched.map { now.timeIntervalSince($0) > staleAfter } ?? false
                    let relative = dir == root ? "" : String(dir.dropFirst(root.count + 1)) + "/"
                    let name = (root as NSString).lastPathComponent

                    func add(_ category: DiskCategory, _ folders: [String], recommended: Bool, note: String = "") {
                        guard !folders.isEmpty else { return }
                        out.append(DiskItem(
                            id: "\(category.rawValue):\(dir)", category: category, name: name,
                            detail: folders.map { relative + $0 }.joined(separator: ", ") + note,
                            action: .remove(folders.map { "\(dir)/\($0)" }),
                            lastUsed: touched, owner: .project(root), recommended: recommended))
                    }

                    if dirs.contains("node_modules"), files.contains("package.json") {
                        add(.modules, ["node_modules"], recommended: stale && locked,
                            note: locked ? "" : " · no lockfile")
                    }
                    var builds: [String] = []
                    if files.contains("package.json") { builds += webOutput.intersection(dirs).sorted() }
                    if files.contains("Podfile"), dirs.contains("Pods") { builds.append("Pods") }
                    if files.contains("Cargo.toml"), dirs.contains("target") { builds.append("target") }
                    if files.contains("Package.swift"), dirs.contains(".build") { builds.append(".build") }
                    if files.contains("build.gradle") || files.contains("build.gradle.kts") {
                        // Not all of `build`: its outputs may be the only copy of a signed release.
                        if list("\(dir)/build").dirs.contains("intermediates") { builds.append("build/intermediates") }
                        builds += [".cxx", ".gradle"].filter(dirs.contains)
                    }
                    add(.builds, builds, recommended: stale)
                }
            }

            guard depth < 10 else { return }
            for name in dirs.sorted() where !neverEntered.contains(name) {
                if depth == 0 && skippedAtHome.contains(name) { continue }
                // Hidden folders hold tools, not projects, except the worktrees agents leave behind.
                if name.hasPrefix("."), !(depth > 0 && [".claude", ".worktrees"].contains(name)) { continue }
                if (name as NSString).pathExtension == "app" { continue }
                visit("\(dir)/\(name)", depth: depth + 1, root: root, locked: locked)
            }
        }
        visit(base, depth: 0, root: nil, locked: false)
        return out
    }

    private static func lastTouched(dir: String, root: String, files: Set<String>) -> Date? {
        (files.filter { $0 != ".DS_Store" }.map { "\(dir)/\($0)" }
            + ["\(dir)/src", "\(root)/.git/index", "\(root)/.git/logs/HEAD"])
            .compactMap(modified).max()
    }

    // MARK: Xcode and simulators

    private static func folder(_ path: String, _ category: DiskCategory, name: String, detail: String? = nil,
                               lastUsed: Date? = nil, owner: DiskItem.Owner = .none,
                               warning: String? = nil, recommended: Bool = false) -> DiskItem {
        DiskItem(id: path, category: category, name: name, detail: detail ?? short(path), action: .remove([path]),
                 lastUsed: lastUsed ?? modified(path), owner: owner, warning: warning, recommended: recommended)
    }

    private static func xcode() -> [DiskItem] {
        let base = "\(home)/Library/Developer/Xcode"
        var out = list("\(base)/DerivedData").dirs.map { name -> DiskItem in
            let path = "\(base)/DerivedData/\(name)"
            let info = NSDictionary(contentsOfFile: "\(path)/info.plist")
            let workspace = info?["WorkspacePath"] as? String
            let title = workspace == nil ? name : name.split(separator: "-").dropLast().joined(separator: "-")
            return folder(path, .xcode, name: title.isEmpty ? name : title,
                          detail: workspace.map { "Derived data · \(short($0))" } ?? "Derived data",
                          lastUsed: info?["LastAccessedDate"] as? Date, owner: .xcode, recommended: true)
        }
        for platform in ["iOS", "watchOS", "tvOS"] {
            out += list("\(base)/\(platform) DeviceSupport").dirs.map {
                folder("\(base)/\(platform) DeviceSupport/\($0)", .xcode, name: $0,
                       detail: "Device support · copied again when you plug one in", owner: .xcode)
            }
        }
        for day in list("\(base)/Archives").dirs {
            out += list("\(base)/Archives/\(day)").dirs.map {
                folder("\(base)/Archives/\(day)/\($0)", .xcode, name: ($0 as NSString).deletingPathExtension,
                       detail: "Archive", owner: .xcode,
                       warning: "Archives hold the symbols needed to read crash reports")
            }
        }
        return out
    }

    private struct SimDevices: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let state: String
            let isAvailable: Bool?
            let dataPathSize: Int64?
            let lastUsedAt: String?
        }
        let devices: [String: [Device]]
    }

    private struct SimRuntime: Decodable {
        let identifier: String
        let runtimeIdentifier: String?
        let path: String?
        let version: String?
        let sizeBytes: Int64?
        let deletable: Bool?
        let lastUsedAt: String?
    }

    private static func simctl<T: Decodable>(_ args: [String], as type: T.Type) -> T? {
        guard let out = Shell.run("/usr/bin/xcrun", ["simctl"] + args, timeout: 30) else { return nil }
        return try? JSONDecoder().decode(type, from: Data(out.utf8))
    }

    private static func simulators() -> [DiskItem] {
        // Without Xcode `xcrun` pops up an offer to install the command line tools.
        guard exists("\(home)/Library/Developer/CoreSimulator"),
              let devices = simctl(["list", "devices", "-j"], as: SimDevices.self)?.devices else { return [] }
        let dates = ISO8601DateFormatter()
        var out: [DiskItem] = []
        for (runtime, list) in devices {
            for device in list {
                let usable = device.isAvailable ?? true
                out.append(DiskItem(
                    id: "sim:\(device.udid)", category: .simulators, name: device.name,
                    detail: usable ? "\(runtimeName(runtime)) · resets it, keeps the simulator" : "Its iOS version is gone",
                    action: usable ? .eraseSimulator(device.udid) : .deleteSimulator(device.udid),
                    bytes: device.dataPathSize ?? 0,
                    lastUsed: device.lastUsedAt.flatMap(dates.date(from:)),
                    warning: usable ? "Apps and data inside reset simulators are lost" : nil,
                    recommended: !usable,
                    busy: device.state == "Shutdown" ? nil : "Simulator is on"))
            }
        }
        var seen: Set<String> = []
        let runtimes = simctl(["runtime", "list", "-j"], as: [String: SimRuntime].self) ?? [:]
        for runtime in runtimes.values.sorted(by: { $0.identifier < $1.identifier }) where runtime.deletable == true {
            // The same image can be registered twice; it only takes up its space once.
            guard seen.insert(runtime.path ?? runtime.identifier).inserted else { continue }
            let users = devices[runtime.runtimeIdentifier ?? ""] ?? []
            out.append(DiskItem(
                id: "runtime:\(runtime.identifier)", category: .simulators,
                name: runtimeName(runtime.runtimeIdentifier ?? runtime.version ?? ""),
                detail: users.isEmpty ? "System image · no simulator uses it"
                    : "System image · \(users.count) simulator\(users.count == 1 ? "" : "s")",
                action: .deleteRuntime(runtime.identifier), bytes: runtime.sizeBytes ?? 0,
                lastUsed: runtime.lastUsedAt.flatMap(dates.date(from:)),
                warning: "Simulator system images have to be downloaded again from Xcode",
                busy: users.contains { $0.state != "Shutdown" } ? "Simulator is on" : nil))
        }
        return out
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-0" → "iOS 27.0"
    static func runtimeName(_ identifier: String) -> String {
        let parts = (identifier.split(separator: ".").last ?? "").split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return identifier }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }

    // MARK: Android

    private static func android() -> [DiskItem] {
        var out: [DiskItem] = []
        for (path, name) in [(".gradle/caches", "Gradle caches"), (".gradle/wrapper/dists", "Gradle versions")]
        where exists("\(home)/\(path)") {
            out.append(folder("\(home)/\(path)", .android, name: name,
                              detail: "Downloaded again by the next build", owner: .gradle, recommended: true))
        }

        let avds = "\(home)/.android/avd"
        var imageUsers: [String: [String]] = [:]
        for file in list(avds).dirs where file.hasSuffix(".avd") {
            let name = String(file.dropLast(4))
            let config = (try? String(contentsOfFile: "\(avds)/\(file)/config.ini", encoding: .utf8)) ?? ""
            if let line = config.split(separator: "\n").first(where: { $0.hasPrefix("image.sysdir.1") }),
               let value = line.split(separator: "=").last {
                imageUsers[value.trimmingCharacters(in: .whitespaces), default: []].append(name)
            }
            let ini = "\(avds)/\(name).ini"
            out.append(DiskItem(
                id: "\(avds)/\(file)", category: .android, name: name.replacingOccurrences(of: "_", with: " "),
                detail: "Emulator", action: .remove(["\(avds)/\(file)"] + (exists(ini) ? [ini] : [])),
                lastUsed: modified("\(avds)/\(file)"), owner: .emulator(name),
                warning: "Deleted emulators have to be created again"))
        }

        let images = "Library/Android/sdk/system-images"
        for version in list("\(home)/\(images)").dirs {
            for flavour in list("\(home)/\(images)/\(version)").dirs {
                let users = imageUsers.filter { $0.key.hasPrefix("system-images/\(version)/\(flavour)/") }
                    .flatMap(\.value).sorted()
                out.append(folder("\(home)/\(images)/\(version)/\(flavour)", .android,
                                  name: "\(version) \(flavour)",
                                  detail: users.isEmpty ? "System image · no emulator uses it"
                                      : "System image · used by \(users.joined(separator: ", "))",
                                  warning: users.isEmpty ? nil : "Emulators stop working without their system image"))
            }
        }
        return out
    }

    // MARK: Caches

    /// Folders in ~/Library/Caches that belong to a developer tool, and whether the tool fills
    /// them again without being asked (browsers for tests need an install command).
    private static let toolCaches: [String: (name: String, automatic: Bool)] = [
        "CocoaPods": ("CocoaPods", true), "Homebrew": ("Homebrew", true), "Yarn": ("Yarn", true),
        "pnpm": ("pnpm metadata", true), "pip": ("pip", true), "node-gyp": ("node-gyp", true),
        "go-build": ("Go build cache", true), "deno": ("Deno", true), "typescript": ("TypeScript", true),
        "org.swift.swiftpm": ("Swift packages", true), "electron": ("Electron", true),
        "ReactNative": ("React Native", true), "ms-playwright": ("Playwright browsers", false),
        "Cypress": ("Cypress", false),
    ]

    private static func packages(work: RunningWork?) -> [DiskItem] {
        let wholes = [(".npm/_cacache", "npm"), ("Library/pnpm/store", "pnpm store"),
                      (".bun/install/cache", "Bun"), (".cargo/registry", "Cargo registry"),
                      (".yarn/berry/cache", "Yarn Berry")]
        var out = wholes.filter { exists("\(home)/\($0.0)") }
            .map { folder("\(home)/\($0.0)", .packages, name: $0.1, recommended: true) }

        // MCP servers run straight out of here, so only the folders nobody is using.
        if let work {
            let npx = "\(home)/.npm/_npx"
            let idle = list(npx).dirs.sorted().map { "\(npx)/\($0)" }.filter { !work.uses($0) }
            if !idle.isEmpty {
                out.append(DiskItem(id: npx, category: .packages, name: "npx",
                                    detail: "\(idle.count) one-off tools not in use", action: .remove(idle),
                                    lastUsed: modified(npx), recommended: true))
            }
        }

        let caches = "\(home)/Library/Caches"
        out += list(caches).dirs.compactMap { name in
            toolCaches[name].map { folder("\(caches)/\(name)", .packages, name: $0.name, recommended: $0.automatic) }
        }
        return out
    }

    private static func appCaches() -> [DiskItem] {
        let caches = "\(home)/Library/Caches"
        let apps = list(caches).dirs.filter { toolCaches[$0] == nil && !$0.lowercased().hasPrefix("com.apple.") }
        return apps.map { folder("\(caches)/\($0)", .apps, name: $0) }
            + list("\(home)/.cache").dirs.map { folder("\(home)/.cache/\($0)", .apps, name: $0) }
    }

    // MARK: Docker

    static var dockerTool: String? {
        ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "\(home)/.docker/bin/docker",
         "/Applications/Docker.app/Contents/Resources/bin/docker"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private static func docker() -> [DiskItem] {
        guard let tool = dockerTool,
              let out = Shell.run(tool, ["system", "df", "--format", "{{.Type}}\t{{.Reclaimable}}"], timeout: 20)
        else { return [] }
        return parseDocker(out)
    }

    static func parseDocker(_ out: String) -> [DiskItem] {
        out.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t")
            guard fields.count == 2, let bytes = parseDockerSize(fields[1]) else { return nil }
            switch fields[0] {
            case "Build Cache":
                return DiskItem(id: "docker:builder", category: .docker, name: "Build cache",
                                detail: "Back with the next docker build", action: .docker(["builder", "prune", "-af"]),
                                bytes: bytes, recommended: true)
            case "Images":
                return DiskItem(id: "docker:images", category: .docker, name: "Unused images",
                                detail: "Not used by any container", action: .docker(["image", "prune", "-af"]),
                                bytes: bytes, warning: "Docker images you built here have to be built again")
            default: return nil
            }
        }
    }

    /// "1.25GB (40%)" → bytes. Docker counts in thousands.
    static func parseDockerSize<S: StringProtocol>(_ text: S) -> Int64? {
        let word = String(text.prefix { $0 != " " })
        let number = word.prefix { $0.isNumber || $0 == "." }
        let units: [String: Double] = ["B": 1, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
        guard let value = Double(number), let unit = units[word.dropFirst(number.count).uppercased()] else { return nil }
        return Int64(value * unit)
    }

    // MARK: Free space

    /// Free space as Finder counts it, and the size of the disk.
    static func volume() -> (free: Int64, total: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: home).resourceValues(forKeys: keys),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return nil }
        return (free, Int64(total))
    }
}

// MARK: - Deleting

enum DiskCleaner {
    enum Failure: Error, Equatable {
        case busy(String)
        case failed(String)

        var text: String {
            switch self {
            case .busy(let why), .failed(let why): why
            }
        }
    }

    /// Folders whose contents may go, but never the folder itself.
    private static let containers = [
        "Library/Caches", "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/Archives",
        "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport",
        "Library/Developer/Xcode/tvOS DeviceSupport", "Library/Android/sdk/system-images",
        ".android/avd", ".cache", ".npm/_npx",
    ]
    private static let wholes: Set<String> = [
        ".npm/_cacache", ".gradle/caches", ".gradle/wrapper/dists", "Library/pnpm/store",
        ".bun/install/cache", ".cargo/registry", ".yarn/berry/cache",
    ]
    private static let projectFolders: Set<String> = [
        "node_modules", ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".angular",
        "Pods", "target", ".build", ".cxx", ".gradle",
    ]

    /// The last gate before anything is deleted for good. It doesn't trust the scan: a path has to
    /// be on this list whatever put it there.
    static func isRemovable(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        let relative = String(path.dropFirst(home.count + 1))
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        if wholes.contains(relative) || containers.contains(where: { relative.hasPrefix($0 + "/") }) { return true }
        guard parts[0] != "Library", !parts[0].hasPrefix(".") else { return false }
        return projectFolders.contains(String(parts.last!)) || relative.hasSuffix("/build/intermediates")
    }

    /// Deletes one item, checking again that nothing has started using it since the scan.
    static func clean(_ item: DiskItem) -> Failure? {
        guard !Demo.isEnabled else { return nil }
        guard let work = try? RunningWork.current() else { return .failed("Couldn't check what's running") }
        if let reason = work.reasonToKeep(item) { return .busy(reason) }

        switch item.action {
        case .remove(let paths):
            guard paths.allSatisfy({ isRemovable($0) }) else {
                log.error("refused to delete \(item.id, privacy: .public)")
                return .failed("Not a folder PortKiller may delete")
            }
            for path in paths {
                var info = stat()
                // Already gone, or replaced by a link since the scan: nothing of ours to delete.
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { continue }
                do {
                    try FileManager.default.removeItem(atPath: path)
                } catch {
                    log.error("delete failed: \(error.localizedDescription, privacy: .public)")
                    return .failed(error.localizedDescription)
                }
            }
            return nil
        case .eraseSimulator(let id): return run("/usr/bin/xcrun", ["simctl", "erase", id])
        case .deleteSimulator(let id): return run("/usr/bin/xcrun", ["simctl", "delete", id])
        case .deleteRuntime(let id): return run("/usr/bin/xcrun", ["simctl", "runtime", "delete", id])
        case .docker(let args):
            guard let tool = DiskScanner.dockerTool else { return .failed("Docker isn't installed") }
            return run(tool, args)
        }
    }

    /// No timeout: stopping one of these halfway is worse than waiting for it.
    private static func run(_ path: String, _ args: [String]) -> Failure? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        task.standardError = errors
        do { try task.run() } catch { return .failed(error.localizedDescription) }
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus != 0 else { return nil }
        let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        log.error("\(path, privacy: .public) failed: \(message, privacy: .public)")
        return .failed(message.isEmpty ? "It didn't work" : String(message.prefix { $0 != "\n" }))
    }
}
