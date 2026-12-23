import Foundation
import Testing
@testable import PortKiller

@Suite struct DiskSafetyTests {
    private func removable(_ path: String) -> Bool { DiskCleaner.isRemovable(path, home: "/Users/me") }

    @Test func onlyRegenerableFoldersMayBeDeleted() {
        #expect(removable("/Users/me/Code/shop/node_modules"))
        #expect(removable("/Users/me/Code/app/android/app/build/intermediates"))
        #expect(removable("/Users/me/Library/Developer/Xcode/DerivedData/Shop-abc"))
        #expect(removable("/Users/me/Library/Caches/CocoaPods"))
        #expect(removable("/Users/me/.gradle/caches"))
    }

    @Test func everythingElseIsRefused() {
        for path in ["/", "/Users/me", "/Users/me/", "/Users/me/Documents", "/Users/me/Library/Caches",
                     "/Users/me/Library/Caches/", "/Users/me/Library/Developer/Xcode/DerivedData",
                     "/Users/me/Code/shop", "/Users/me/Code/shop/src", "/Users/me/Code/app/build",
                     "/Users/me/node_modules", "/Users/me/.vscode/extensions/x/node_modules",
                     "/Users/me/Library/Caches/../Mail", "/Users/other/Code/shop/node_modules",
                     "/Users/me/.ssh/id_ed25519", "/usr/local/lib/node_modules"] {
            #expect(!removable(path), "\(path)")
        }
    }

    private func item(_ path: String, owner: DiskItem.Owner = .none) -> DiskItem {
        DiskItem(id: path, category: .modules, name: "x", detail: "", action: .remove([path]), owner: owner)
    }

    @Test func whatIsRunningIsKept() {
        let work = RunningWork(commands: ["node /c/shop/node_modules/.bin/vite",
                                          "/Applications/Xcode.app/Contents/MacOS/Xcode",
                                          "/sdk/emulator/qemu-system-aarch64 -avd Pixel_6 -netdelay none"],
                               folders: ["/c/api/packages/web"])
        #expect(work.reasonToKeep(item("/c/shop/node_modules")) != nil)
        #expect(work.reasonToKeep(item("/c/api/node_modules", owner: .project("/c/api"))) != nil)
        #expect(work.reasonToKeep(item("/x", owner: .xcode)) != nil)
        #expect(work.reasonToKeep(item("/x", owner: .emulator("Pixel_6"))) != nil)
        #expect(work.reasonToKeep(item("/x", owner: .emulator("Pixel"))) == nil)
        #expect(work.reasonToKeep(item("/x", owner: .gradle)) == nil)
        #expect(work.reasonToKeep(item("/c/api-old/node_modules", owner: .project("/c/api-old"))) == nil)
    }
}

@Suite struct DiskCleanTests {
    /// Really deletes, inside this package's own build folder.
    @Test func deletesTheFolderAndNothingItLinksTo() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
        guard package.hasPrefix(NSHomeDirectory() + "/") else { return }
        let files = FileManager.default
        let base = "\(package)/.build/clean-test-\(UUID().uuidString)"
        defer { try? files.removeItem(atPath: base) }
        try files.createDirectory(atPath: "\(base)/shop/node_modules/a", withIntermediateDirectories: true)
        try files.createDirectory(atPath: "\(base)/linked", withIntermediateDirectories: true)
        try files.createDirectory(atPath: "\(base)/precious", withIntermediateDirectories: true)
        #expect(files.createFile(atPath: "\(base)/precious/file", contents: Data([1])))
        try files.createSymbolicLink(atPath: "\(base)/shop/node_modules/link", withDestinationPath: "\(base)/precious")
        try files.createSymbolicLink(atPath: "\(base)/linked/node_modules", withDestinationPath: "\(base)/precious")

        func clean(_ path: String) -> DiskCleaner.Failure? {
            DiskCleaner.clean(DiskItem(id: path, category: .modules, name: "x", detail: "", action: .remove([path])))
        }
        #expect(clean("\(base)/shop/node_modules") == nil)
        #expect(!files.fileExists(atPath: "\(base)/shop/node_modules"))
        #expect(files.fileExists(atPath: "\(base)/shop"))
        _ = clean("\(base)/linked/node_modules")
        #expect(clean("\(base)/precious") != nil)
        #expect(files.fileExists(atPath: "\(base)/precious/file"))
    }
}

@Suite struct DiskScanTests {
    private func withFolder(_ body: (String) throws -> Void) throws {
        let base = NSTemporaryDirectory() + "portkiller-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        try body(base)
    }

    private func write(_ path: String, bytes: Int = 10) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: URL(fileURLWithPath: path))
    }

    @Test func projectsNeedTheFileThatRecreatesThem() throws {
        try withFolder { base in
            try write("\(base)/shop/package.json")
            try write("\(base)/shop/package-lock.json")
            try write("\(base)/shop/node_modules/a/package.json")
            try write("\(base)/shop/node_modules/a/node_modules/b/index.js")
            try write("\(base)/shop/apps/web/package.json")
            try write("\(base)/shop/apps/web/.next/out.js")
            try write("\(base)/photos/target/one.jpg")
            try write("\(base)/loose/node_modules/a.js")

            let items = DiskScanner.projects(under: base)
            #expect(Set(items.flatMap(\.paths)) == ["\(base)/shop/node_modules", "\(base)/shop/apps/web/.next"])
            #expect(items.allSatisfy { $0.name == "shop" && !$0.recommended })

            let later = DiskScanner.projects(under: base, now: Date().addingTimeInterval(60 * 86_400))
            #expect(later.allSatisfy { $0.recommended })
        }
    }

    @Test func worktreesAreFoundAndMissingLockfilesAreNotTicked() throws {
        try withFolder { base in
            let tree = "\(base)/shop/.claude/worktrees/fix"
            try write("\(base)/shop/package.json")
            try write("\(tree)/.git")
            try write("\(tree)/package.json")
            try write("\(tree)/node_modules/a.js")
            let items = DiskScanner.projects(under: base, now: Date().addingTimeInterval(60 * 86_400))
            #expect(items.map(\.name) == ["fix"])
            #expect(items.first?.recommended == false)
        }
    }

    @Test func hardLinksOnlyCountWhenTheLastOneGoes() throws {
        try withFolder { base in
            try write("\(base)/store/file", bytes: 1_000_000)
            try FileManager.default.createDirectory(atPath: "\(base)/project", withIntermediateDirectories: true)
            try FileManager.default.linkItem(atPath: "\(base)/store/file", toPath: "\(base)/project/file")
            #expect(DiskScanner.allocatedSize("\(base)/project") < 100_000)
            let both = DiskScanner.allocatedSize(base)
            #expect(both >= 1_000_000 && both < 1_200_000)
        }
    }

    @Test func dockerSizesAndVolumes() {
        #expect(DiskScanner.parseDockerSize("1.25GB (40%)") == 1_250_000_000)
        #expect(DiskScanner.parseDockerSize("0B") == 0)
        #expect(DiskScanner.parseDockerSize("12.5kB") == 12_500)
        #expect(DiskScanner.parseDockerSize("nope") == nil)
        let items = DiskScanner.parseDocker("Images\t2GB (50%)\nContainers\t1MB (10%)\nLocal Volumes\t9GB (100%)\nBuild Cache\t3GB\n")
        #expect(items.map(\.id) == ["docker:images", "docker:builder"])
    }

    @Test func runtimeNames() {
        #expect(DiskScanner.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-27-0") == "iOS 27.0")
    }
}

@Suite struct MineTests {
    private func mine(_ command: String, bundle: String? = nil) -> Bool {
        Scanner.group(rows: [RawProc(pid: 10, ppid: 1, cpu: 0, rssKB: 1, elapsed: 1, command: command)],
                      ports: [10: [5000]], exposed: [:], ownPid: 999, appBundle: { _ in bundle })[0].isMine
    }

    @Test func devToolsAndOwnProgramsAreMineAndTheRestIsNot() {
        #expect(mine("node /c/shop/node_modules/.bin/vite"))
        #expect(mine("/Users/me/Code/api/bin/server --port 5000"))
        #expect(mine("adb -L tcp:5037 fork-server server"))
        #expect(mine("/Applications/Docker.app/Contents/MacOS/com.docker.backend", bundle: "/Applications/Docker.app"))
        #expect(!mine("/usr/libexec/rapportd"))
        #expect(!mine("/Applications/Google Drive.app/Contents/MacOS/Google Drive", bundle: "/Applications/Google Drive.app"))
        #expect(!mine("/Applications/Visual Studio Code.app/Contents/MacOS/Electron"))
    }
}
