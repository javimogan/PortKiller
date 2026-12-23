import SwiftUI

/// `PORTKILLER_DEV=1` opens a floating window with the same UI, so `./dev.sh` can rebuild and
/// relaunch without you having to click the menu bar item after every change.
let isDevMode = ProcessInfo.processInfo.environment["PORTKILLER_DEV"] == "1"

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var devWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard isDevMode else {
            // Let the menu bar item appear first, so the alert can point at an icon that is
            // already on screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                AppState.shared.offerLaunchAtLoginOnFirstRun()
            }
            return
        }

        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "PortKiller — dev"
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: MenuView().environmentObject(AppState.shared))
        window.level = .floating
        window.isReleasedWhenClosed = false
        // Keeps the window where you left it across the rebuild-relaunch cycle.
        window.setFrameAutosaveName("PortKillerDevWindow")
        // Screenshots want a canonical size and a title without the dev suffix; the everyday
        // dev window keeps whatever size you last dragged it to.
        if Demo.isEnabled {
            window.title = "PortKiller"
            window.setContentSize(NSSize(width: 540, height: 640))
        }
        // `PORTKILLER_BACKGROUND=1` shows the window without taking focus, so scripted screenshots
        // don't steal the keystrokes of whatever you're typing in at the time.
        if ProcessInfo.processInfo.environment["PORTKILLER_BACKGROUND"] == "1" {
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        devWindow = window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct PortKillerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState.shared

    init() {
        // `PortKiller --disk` prints what the Disk tab would list. It never deletes.
        if CommandLine.arguments.contains("--disk") {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                var items: [DiskItem] = []
                for await event in DiskScanner.scan() {
                    if case .measured(let item) = event, item.bytes >= DiskScanner.minimumBytes { items.append(item) }
                }
                for item in items.sorted(by: { ($0.category.rawValue, $1.bytes) < ($1.category.rawValue, $0.bytes) }) {
                    print([item.recommended && item.busy == nil ? "[x]" : "[ ]", item.category.rawValue,
                           diskSize(item.bytes), item.name, item.detail, item.busy ?? "",
                           item.lastUsed.map { shortDuration(Date().timeIntervalSince($0)) } ?? ""]
                        .joined(separator: " | "))
                }
                done.signal()
            }
            done.wait()
            exit(0)
        }
        // `PortKiller --list` prints what the menu would show. Handy for debugging detection.
        if CommandLine.arguments.contains("--list") {
            let system = SystemStats.sample()
            print(String(format: "system: cpu %.1f%%  ram %.0fMB (%.0f%%)",
                         system.cpuPercent, system.ramUsedMB, system.ramPercent))
            let groups: [ProcGroup]
            do {
                groups = try Scanner.scan()
            } catch {
                FileHandle.standardError.write(Data("scan failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            for group in groups {
                let ports = group.ports.map { ":\($0)" }.joined(separator: " ")
                print(String(format: "%@ %-16@ %-22@ cpu %5.1f%%  ram %6.0fMB  pids %d  %@ %@",
                             group.isDev ? "DEV " : "    ",
                             group.label,
                             group.project ?? "-",
                             group.cpu, group.rssMB, group.pids.count,
                             ports, [group.appBundle.map { "icon:\(($0 as NSString).lastPathComponent)" },
                                     group.isProtected ? "[protected]" : nil,
                                     group.uptime.map { "up \(shortDuration($0))" }]
                                 .compactMap { $0 }.joined(separator: " ")))
            }
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(state)
        } label: {
            Image(systemName: "bolt.horizontal.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
