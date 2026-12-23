import SwiftUI
import ServiceManagement

/// Where the list stands. Without it a failed or unfinished scan looks exactly like an empty
/// machine, and "Nothing running" is the one thing this app must never say by mistake.
enum ScanPhase: Equatable {
    case loading
    case ready
    case failed(String)
}

/// A line in the footer saying how the last kill went.
struct Notice: Equatable, Identifiable {
    enum Kind { case success, failure }
    let id = UUID()
    let kind: Kind
    let text: String
}

@MainActor
final class AppState: ObservableObject {
    /// Shared so the menu bar popover and the dev window show the same live state.
    static let shared = AppState()

    @Published private(set) var groups: [ProcGroup] = []
    @Published private(set) var system = SystemUsage()
    @Published private(set) var phase = ScanPhase.loading
    @Published private(set) var isScanning = false
    /// A refresh the user asked for, as opposed to the silent 3s poll: only this one spins.
    @Published private(set) var isManualRefresh = false
    @Published private(set) var notice: Notice?

    /// Not the old "showAll" key, from before this covered Ports too: a "Show all" ticked for the old
    /// list would otherwise keep everyone else's processes in the new one.
    @Published var showAll = UserDefaults.standard.bool(forKey: "showEverything") {
        didSet { UserDefaults.standard.set(showAll, forKey: "showEverything") }
    }

    @Published var tab = ListTab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .processes {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "tab") }
    }
    @Published var search = ""
    @Published var selection: Set<Int32> = []

    /// Roots that were sent a signal and haven't gone yet. They stay listed, marked as stopping,
    /// until a scan no longer finds them — removing them straight away let a scan that was
    /// already running put them back, which looked like the kill had failed.
    @Published private(set) var terminating: Set<Int32> = []

    private struct KillBatch {
        let id = UUID()
        let what: String
        let freedMB: Double
        var pending: Set<Int32>
        let deadline: Date
    }
    private var batches: [KillBatch] = []

    private var timer: Timer?
    private var refreshQueued = false
    private var noticeTask: Task<Void, Never>?

    // MARK: - What's listed

    var visible: [ProcGroup] {
        (showAll ? groups : groups.filter(\.isMine)).filter(matchesSearch)
    }
    /// How many entries "Show all" would add to the current tab.
    var hiddenCount: Int {
        let hidden = groups.filter { !$0.isMine }
        return tab == .ports ? hidden.reduce(0) { $0 + $1.ports.count } : hidden.count
    }
    var totalCPU: Double { visible.reduce(0) { $0 + $1.cpu } }
    var totalRAM: Double { visible.reduce(0) { $0 + $1.rssMB } }
    var killable: [ProcGroup] { visible.filter { !$0.isProtected && !terminating.contains($0.id) } }

    /// Heaviest first, and by memory rather than CPU: CPU moves on every refresh, and rows that
    /// swap places every 3 seconds can't be clicked.
    var apps: [AppEntry] {
        Dictionary(grouping: visible, by: \.label)
            .map { AppEntry(label: $0.key, instances: $0.value) }
            .sorted {
                if $0.instances[0].isDev != $1.instances[0].isDev { return $0.instances[0].isDev }
                if $0.rssMB != $1.rssMB { return $0.rssMB > $1.rssMB }
                return $0.label < $1.label
            }
    }

    /// Yours only, until you search: "who is on port 5000?" has to find the answer even when it
    /// is a system process that isn't a dev tool.
    var portEntries: [PortEntry] {
        let query = searchQuery
        return groups
            .filter { showAll || !query.isEmpty || $0.isMine }
            .flatMap { group in group.ports.map { PortEntry(port: $0, group: group) } }
            .filter { query.isEmpty || String($0.port).contains(query) || groupMatches($0.group, query) }
            .sorted { ($0.port, $0.group.id) < ($1.port, $1.group.id) }
    }

    /// What the current tab has on screen, which is all a selection may act on: nothing gets
    /// killed from behind a search or from a tab you're no longer looking at.
    var listed: [ProcGroup] {
        switch tab {
        case .processes: return visible
        case .apps: return apps.flatMap(\.instances)
        case .ports:
            var seen: Set<Int32> = []
            return portEntries.map(\.group).filter { seen.insert($0.id).inserted }
        case .disk: return []
        }
    }

    var selected: [ProcGroup] {
        listed.filter { selection.contains($0.id) && !terminating.contains($0.id) }
    }
    var selectedCPU: Double { selected.reduce(0) { $0 + $1.cpu } }
    var selectedRAM: Double { selected.reduce(0) { $0 + $1.rssMB } }

    /// A search that is nothing but a port number, so the empty state can say the port is free.
    var searchedPort: Int? {
        let query = searchQuery.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        guard let port = Int(query), (1...65_535).contains(port) else { return nil }
        return port
    }

    private var searchQuery: String {
        search.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private func groupMatches(_ group: ProcGroup, _ query: String) -> Bool {
        group.label.lowercased().contains(query)
            || group.project?.lowercased().contains(query) == true
            || String(group.id).contains(query)
    }

    private func matchesSearch(_ group: ProcGroup) -> Bool {
        let query = searchQuery
        let port = query.hasPrefix(":") ? String(query.dropFirst()) : query
        return query.isEmpty || groupMatches(group, query)
            || group.ports.contains { String($0).contains(port) }
    }

    // MARK: - Selection

    func toggleSelection(_ id: Int32) {
        guard !terminating.contains(id) else { return }
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    /// All-or-nothing, for selecting an app with several instances in one click.
    func toggleSelection(_ ids: [Int32]) {
        let ids = ids.filter { !terminating.contains($0) }
        if ids.allSatisfy(selection.contains) {
            selection.subtract(ids)
        } else {
            selection.formUnion(ids)
        }
    }

    func selectAllListed() {
        selection = Set(listed.filter { !$0.isProtected && !terminating.contains($0.id) }.map(\.id))
    }

    // MARK: - Scanning

    func refresh(manual: Bool = false) {
        if manual { isManualRefresh = true }
        // A kill or a click during a scan wants the state after it, not the one being read now.
        guard !isScanning else { refreshQueued = true; return }
        isScanning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { (groups: try Scanner.scan(), system: SystemStats.sample()) }
            }.value
            switch result {
            case .success(let snapshot):
                self.groups = snapshot.groups
                self.system = snapshot.system
                self.phase = .ready
                self.settleKills(present: Set(snapshot.groups.map(\.id)))
                // Drop anything that died or got filtered out, so the selection can't go stale.
                self.selection.formIntersection(Set(snapshot.groups.map(\.id)))
            case .failure(let error):
                log.error("scan failed: \(error.localizedDescription, privacy: .public)")
                // Keep showing the last good list if there is one; a blip shouldn't blank it.
                if self.groups.isEmpty {
                    self.phase = .failed(error.localizedDescription)
                }
            }
            self.isScanning = false
            self.isManualRefresh = false
            if self.refreshQueued {
                self.refreshQueued = false
                self.refresh()
            }
        }
    }

    /// Poll only while the popover is open — a background timer is exactly the battery drain
    /// this app exists to avoid.
    func startPolling() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Killing

    func kill(_ group: ProcGroup, force: Bool = false) {
        kill([group], force: force)
    }

    func killAll() {
        kill(killable)
    }

    func killSelected() {
        kill(selected)
    }

    func kill(_ targets: [ProcGroup], force: Bool = false) {
        let targets = targets.filter { !terminating.contains($0.id) }
        guard !targets.isEmpty else { return }

        var refused: [ProcGroup] = []
        var sent: [ProcGroup] = []
        for group in targets {
            if Scanner.kill(pids: group.pids, force: force) == .notPermitted {
                refused.append(group)
            } else {
                sent.append(group)
            }
        }
        selection.subtract(targets.map(\.id))

        if !refused.isEmpty {
            show(.failure, "Couldn't stop \(describe(refused)): not permitted")
        }
        guard !sent.isEmpty else { return }

        if Demo.isEnabled {
            // Nothing really dies in demo mode, so report what a real kill would have said.
            show(.success, "Stopped \(describe(sent)) · freed \(memorySize(sent.reduce(0) { $0 + $1.rssMB }))")
            return
        }

        let ids = Set(sent.map(\.id))
        terminating.formUnion(ids)
        // SIGKILL follows at 2.5s; a process still there well after that isn't going to leave.
        let deadline = Date().addingTimeInterval(7)
        batches.append(KillBatch(what: describe(sent),
                                 freedMB: sent.reduce(0) { $0 + $1.rssMB },
                                 pending: ids,
                                 deadline: deadline))
        // Check back even if the panel is closed by then, so the outcome isn't lost.
        for delay in [0.6, 3.0, 7.5] {
            Task {
                try? await Task.sleep(for: .seconds(delay))
                self.refresh()
            }
        }
    }

    private func settleKills(present: Set<Int32>) {
        let now = Date()
        var remaining: [KillBatch] = []
        for var batch in batches {
            batch.pending.formIntersection(present)
            if batch.pending.isEmpty {
                show(.success, "Stopped \(batch.what) · freed \(memorySize(batch.freedMB))")
            } else if now >= batch.deadline {
                let names = groups.filter { batch.pending.contains($0.id) }
                show(.failure, "\(names.isEmpty ? batch.what : describe(names)) is still running")
            } else {
                remaining.append(batch)
                continue
            }
        }
        batches = remaining
        terminating = remaining.reduce(into: Set<Int32>()) { $0.formUnion($1.pending) }
    }

    private func describe(_ groups: [ProcGroup]) -> String {
        if groups.count == 1 { return groups[0].label }
        let labels = Set(groups.map(\.label))
        return labels.count == 1 ? "\(groups.count) \(groups[0].label) instances" : "\(groups.count) processes"
    }

    func show(_ kind: Notice.Kind, _ text: String) {
        notice = Notice(kind: kind, text: text)
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(kind == .failure ? 8 : 5))
            guard !Task.isCancelled else { return }
            self.notice = nil
        }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    // MARK: - First run

    /// Asked once, on the first launch of an installed copy. It doubles as the only chance to
    /// tell a new user where the app actually went: a menu bar app with no Dock icon and no
    /// window is easy to install and never find.
    func offerLaunchAtLoginOnFirstRun() {
        let key = "didAskLaunchAtLogin"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key),
              Bundle.main.bundleURL.pathExtension == "app",
              SMAppService.mainApp.status != .enabled else { return }
        defaults.set(true, forKey: key)

        let alert = NSAlert()
        alert.messageText = "Open PortKiller at login?"
        alert.informativeText = """
            PortKiller lives in the menu bar — look for the ⚡ icon at the top right of the \
            screen. Opening it at login keeps it there whenever you're working.

            You can change this any time in the ⚙️ menu.
            """
        alert.addButton(withTitle: "Open at Login")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            launchAtLogin = true
        }
    }

    // MARK: - Uninstall

    /// Removes the login item, forgets the stored preferences and puts the bundle in the Trash,
    /// which is recoverable — deleting outright would leave the user no way back.
    func uninstall() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else {
            // A bare `swift build` binary has no bundle to move; nothing to uninstall.
            NSSound.beep()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Move PortKiller to the Trash?"
        alert.informativeText = """
            PortKiller quits, stops opening at login, and its app goes to the Trash. \
            Nothing else on your Mac is touched, and you can put it back from the Trash.
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        try? SMAppService.mainApp.unregister()
        if let identifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }

        NSWorkspace.shared.recycle([bundle]) { _, error in
            DispatchQueue.main.async {
                if let error {
                    let failure = NSAlert(error: error)
                    failure.messageText = "Couldn't move PortKiller to the Trash"
                    failure.runModal()
                    return
                }
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: - Login item

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                log.error("login item toggle failed: \(error.localizedDescription, privacy: .public)")
            }
            objectWillChange.send()
        }
    }
}
