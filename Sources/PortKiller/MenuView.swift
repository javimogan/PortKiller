import SwiftUI

struct MenuView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var disk = DiskState.shared
    @State private var confirmKillAll = false
    @State private var confirmReset: Task<Void, Never>?
    @State private var listHeight: CGFloat = 240
    /// The row the arrow keys are on. Separate from the selection, as in Finder: moving through
    /// the list shouldn't change what the kill button is about to act on.
    @State private var cursor: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            toolbar
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 540)
        .background { shortcuts }
        .animation(.easeOut(duration: 0.15), value: state.selection)
        .animation(.easeOut(duration: 0.2), value: state.notice)
        // Opening the panel hands keyboard focus to the first focusable control, which then wears
        // the accent-coloured focus ring as if it were selected. Focus goes to the search field on
        // purpose instead (type a port, see who holds it), and its ring is the only one wanted.
        .focusEffectDisabled()
        .onAppear {
            state.startPolling()
            if state.tab == .disk { disk.scanIfNeeded() }
            // The popover's window becomes key a moment after the view appears.
            DispatchQueue.main.async { searchFocused = true }
        }
        .onDisappear {
            state.stopPolling()
            // A search left behind would make the list look short the next time it's opened.
            state.search = ""
            cursor = nil
            cancelKillAll()
        }
        // "Sure?" must mean the list you're looking at, not the one from before a search.
        .onChange(of: state.tab) {
            cursor = nil
            cancelKillAll()
            if state.tab == .disk { disk.scanIfNeeded() }
        }
        .onChange(of: disk.selection) { cancelKillAll() }
        .onChange(of: state.search) { cursor = nil; cancelKillAll() }
        .onChange(of: state.killable.map(\.id)) { cancelKillAll() }
        .onChange(of: rowKeys) { if let cursor, !rowKeys.contains(cursor) { self.cursor = nil } }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("PortKiller")
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            // The whole machine, not just the rows below: that is what drains the battery.
            Chip(text: String(format: "%.0f%% CPU", state.system.cpuPercent),
                 tint: cpuTint(state.system.cpuPercent))
                .help(String(format: "System-wide CPU. Listed here: %.0f%%", state.totalCPU))
            Chip(text: memoryText(state.system.ramUsedMB), tint: .secondary)
                .help(String(format: "Memory in use system-wide. Listed here: %@",
                             memoryText(state.totalRAM)))
            Group {
                if state.isManualRefresh || state.phase == .loading {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.65)
                } else {
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .pointerCursor()
                    .help("Refresh (⌘R)")
                    .accessibilityLabel("Refresh")
                }
            }
            .frame(width: 18, height: 18)
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 7)
    }

    // MARK: - Tabs and search

    private func count(of tab: ListTab) -> Int {
        switch tab {
        case .processes: state.visible.count
        case .apps: state.apps.count
        case .ports: state.portEntries.count
        case .disk: 0
        }
    }

    private func refresh() {
        if state.tab == .disk { disk.scan() } else { state.refresh(manual: true) }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("View", selection: $state.tab) {
                ForEach(ListTab.allCases) { tab in
                    Text(tab == .disk ? tab.title : "\(tab.title) \(count(of: tab))").tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("⌘1 Processes · ⌘2 Apps · ⌘3 Ports · ⌘4 Disk")

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(state.tab == .disk ? "Project, tool…" : "Name, port…", text: $state.search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { moveCursor(by: 1) }
                    .onKeyPress(.upArrow) { moveCursor(by: -1) }
                    .onKeyPress(.return) { toggleCursorRow() }
                    .onKeyPress(.escape) { escape() }
                    .accessibilityLabel("Search")
                if !state.search.isEmpty {
                    Button {
                        state.search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Clear search (Esc)")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(searchFocused ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1)
            )
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - List

    @ViewBuilder
    private var content: some View {
        if state.tab == .disk {
            diskContent
        } else {
            processContent
        }
    }

    private var diskSections: [DiskState.Section] { disk.sections(matching: state.search) }

    /// A search opens every category it finds something in.
    private func isOpen(_ section: DiskState.Section) -> Bool {
        disk.expanded.contains(section.category) || !state.search.isEmpty
    }

    @ViewBuilder
    private var diskContent: some View {
        DiskSummary(disk: disk)
        Divider()
        let sections = diskSections
        if sections.isEmpty && disk.isScanning {
            placeholder {
                ProgressView().controlSize(.small)
            } title: {
                "Looking for space to free…"
            } detail: {
                "Nothing is deleted until you say so"
            }
        } else {
            list(isEmpty: sections.isEmpty) {
                ForEach(sections) { section in
                    DiskCategoryRow(section: section, disk: disk)
                    if isOpen(section) {
                        ForEach(section.items) { DiskItemRow(item: $0, disk: disk) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var processContent: some View {
        switch state.phase {
        case .loading where state.groups.isEmpty:
            loadingState
        case .failed(let message):
            failedState(message)
        default:
            switch state.tab {
            case .processes:
                list(isEmpty: state.visible.isEmpty) {
                    ForEach(state.visible) { group in
                        ProcessRow(group: group)
                    }
                }
            case .apps:
                list(isEmpty: state.apps.isEmpty) {
                    ForEach(state.apps) { app in
                        AppRow(app: app)
                    }
                }
            case .ports:
                list(isEmpty: state.portEntries.isEmpty) {
                    ForEach(state.portEntries) { entry in
                        PortRow(entry: entry)
                    }
                }
            case .disk: EmptyView()
            }
        }
    }

    @ViewBuilder
    private func list<Rows: View>(isEmpty: Bool, @ViewBuilder rows: () -> Rows) -> some View {
        if isEmpty {
            emptyState
        } else {
            let rows = rows()
            // A ScrollView asks for almost no height of its own, so left alone the panel shrinks to
            // about three rows. Measuring the rows lets it grow with them, up to the cap.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        rows
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                }
                .frame(height: min(listHeight, 500))
                .environment(\.keyboardCursor, cursor)
                .onChange(of: cursor) {
                    guard let cursor else { return }
                    withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(cursor) }
                }
            }
        }
    }

    private var loadingState: some View {
        placeholder {
            ProgressView().controlSize(.small)
        } title: {
            "Looking for running servers…"
        } detail: {
            nil
        }
    }

    private func failedState(_ message: String) -> some View {
        placeholder {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.orange)
        } title: {
            "Couldn't read running processes"
        } detail: {
            "\(message). Try again in a moment."
        } action: {
            Button("Try Again") { state.refresh(manual: true) }
                .controlSize(.small)
        }
    }

    /// A port that's taken but not listed here, so "no matches" doesn't read as "it's free".
    private func holder(of port: Int) -> ProcGroup? {
        state.groups.first { $0.ports.contains(port) }
    }

    @ViewBuilder
    private var emptyState: some View {
        if state.tab != .disk, let port = state.searchedPort {
            if let holder = holder(of: port) {
                placeholder {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                } title: {
                    ":\(String(port)) is taken by \(holder.label)"
                } detail: {
                    "It isn't a dev tool, so this tab hides it."
                } action: {
                    Button("Show in Ports") { state.tab = .ports }
                        .controlSize(.small)
                }
            } else {
                placeholder {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.green)
                } title: {
                    "Port \(String(port)) is free"
                } detail: {
                    "Nothing on this Mac is listening on :\(String(port))"
                }
            }
        } else if !state.search.isEmpty {
            placeholder {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22))
                    .foregroundStyle(.tertiary)
            } title: {
                "No matches"
            } detail: {
                "Nothing here matches “\(state.search)”"
            }
        } else if state.tab == .disk {
            placeholder {
                Image(systemName: "sparkles")
                    .font(.system(size: 22))
                    .foregroundStyle(.tertiary)
            } title: {
                "Nothing to clean up"
            } detail: {
                "No developer leftovers worth deleting"
            }
        } else {
            placeholder {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.tertiary)
            } title: {
                state.tab == .ports ? "None of your apps has a port open" : "Nothing of yours is running"
            } detail: {
                "Your battery thanks you"
            }
        }
    }

    private func placeholder<Icon: View>(
        @ViewBuilder icon: () -> Icon,
        title: () -> String,
        detail: () -> String?,
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(spacing: 7) {
            icon()
                .frame(height: 26)
            Text(title())
                .font(.system(size: 13, weight: .medium))
            if let detail = detail() {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            action()
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 34)
    }

    // MARK: - Footer

    /// The same button either way — only the wording changes with the selection.
    private var killTitle: String {
        let selected = state.selected
        guard !selected.isEmpty else {
            let count = state.killable.count
            return confirmKillAll ? "Kill \(count) \(count == 1 ? "Process" : "Processes")?" : "Kill All"
        }
        let what = selected.count == 1 ? selected[0].label : "\(selected.count) Processes"
        return "Kill \(what) · \(memorySize(state.selectedRAM))"
    }

    private var killHelp: String {
        guard !state.selected.isEmpty else {
            return confirmKillAll
                ? "Click again to kill everything listed"
                : "Kill everything listed, except protected entries"
        }
        let cpu = state.selectedCPU
        let cpuPart = cpu >= 0.5 ? String(format: ", %.0f%% CPU", cpu) : ""
        return "Frees \(memoryText(state.selectedRAM))\(cpuPart) (⌘⌫)"
    }

    /// The Ports tab lists system processes whatever "Show all" says, so "Kill all" stays out of
    /// it. Selecting rows there still works.
    private var offersKillAll: Bool {
        state.tab != .ports && state.tab != .disk && !state.killable.isEmpty
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let notice = state.notice {
                NoticeView(notice: notice) { state.dismissNotice() }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if state.tab == .disk {
                Text(diskHint.text)
                    .font(.system(size: 11))
                    .foregroundStyle(diskHint.isWarning ? Color.orange : Color.secondary)
                    .lineLimit(2)
                    .help(diskHint.text)
            } else {
                Toggle(state.showAll || state.hiddenCount == 0 ? "Show all" : "Show all (\(state.hiddenCount) hidden)",
                       isOn: $state.showAll)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .pointerCursor()
                    .help("Adds macOS, other apps and your editor")
            }

            Spacer(minLength: 4)

            if state.tab == .disk {
                Button(freeTitle, action: freeButtonPressed)
                    .controlSize(.small)
                    .tint(.red)
                    .buttonStyle(.borderedProminent)
                    .pointerCursor()
                    .disabled(disk.isScanning || disk.cleaning != nil || diskSelected.isEmpty)
                    .help("Deletes what's ticked for good, without going through the Trash (⌘⌫)")
            } else if offersKillAll || !state.selected.isEmpty {
                Button(killTitle, action: killButtonPressed)
                    .controlSize(.small)
                    .tint(.red)
                    .buttonStyle(.borderedProminent)
                    .pointerCursor()
                    .help(killHelp)
            }

            settingsMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 40)
    }

    private var diskSelected: [DiskItem] { disk.selected(matching: state.search) }

    private var diskHint: (text: String, isWarning: Bool) {
        if let warning = diskSelected.compactMap(\.warning).first { return (warning, true) }
        return ("Deleted for good, not moved to the Trash", false)
    }

    private var freeTitle: String {
        if let cleaning = disk.cleaning { return "Deleting \(cleaning.done) of \(cleaning.total)…" }
        let items = diskSelected
        guard !items.isEmpty else { return "Free Up Space" }
        return confirmKillAll
            ? "Delete \(items.count) \(items.count == 1 ? "Item" : "Items")?"
            : "Free \(diskSize(items.reduce(0) { $0 + $1.bytes }))"
    }

    private func freeButtonPressed() {
        let items = diskSelected
        guard !items.isEmpty, !disk.isScanning, disk.cleaning == nil else { return }
        if confirmKillAll {
            cancelKillAll()
            disk.clean(items)
        } else {
            askToConfirm()
        }
    }

    private var settingsMenu: some View {
        Menu {
            Button("About PortKiller") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.orderFrontStandardAboutPanel(nil)
            }
            Divider()
            Toggle("Launch at Login", isOn: Binding(
                get: { state.launchAtLogin },
                set: { state.launchAtLogin = $0 }
            ))
            Divider()
            Button("Uninstall PortKiller…") { state.uninstall() }
            Divider()
            Button("Quit PortKiller") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerCursor()
        .help("Settings")
        .accessibilityLabel("Settings")
    }

    private func killButtonPressed() {
        // An explicit selection needs no confirmation; wiping the whole list does.
        if !state.selected.isEmpty {
            state.killSelected()
        } else if confirmKillAll {
            cancelKillAll()
            state.killAll()
        } else {
            askToConfirm()
        }
    }

    private func askToConfirm() {
        confirmKillAll = true
        confirmReset?.cancel()
        confirmReset = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            confirmKillAll = false
        }
    }

    private func cancelKillAll() {
        confirmReset?.cancel()
        confirmReset = nil
        confirmKillAll = false
    }

    // MARK: - Keyboard

    /// The rows of the current tab, top to bottom, as the cursor walks them.
    private var rowKeys: [String] {
        switch state.tab {
        case .processes: state.visible.map(RowKey.process)
        case .apps: state.apps.map(RowKey.app)
        case .ports: state.portEntries.map(RowKey.port)
        case .disk: diskSections.flatMap { section in
            [RowKey.disk(section.category)] + (isOpen(section) ? section.items.map { RowKey.disk($0) } : [])
        }
        }
    }

    /// What the cursor row would kill: one process, or every killable copy of an app.
    private var cursorTargets: [ProcGroup] {
        guard let cursor else { return [] }
        switch state.tab {
        case .processes:
            return state.visible.filter { RowKey.process($0) == cursor && !$0.isProtected }
        case .apps:
            return state.apps.first { RowKey.app($0) == cursor }?.killable ?? []
        case .ports:
            return state.portEntries.filter { RowKey.port($0) == cursor && !$0.group.isProtected }
                .map(\.group)
        case .disk: return []
        }
    }

    private func moveCursor(by step: Int) -> KeyPress.Result {
        let keys = rowKeys
        guard !keys.isEmpty else { return .ignored }
        let index = cursor.flatMap(keys.firstIndex(of:)) ?? (step > 0 ? -1 : keys.count)
        cursor = keys[min(max(index + step, 0), keys.count - 1)]
        return .handled
    }

    private func toggleCursorRow() -> KeyPress.Result {
        if state.tab == .disk {
            for section in diskSections {
                if RowKey.disk(section.category) == cursor { disk.toggle(section); return .handled }
                if let item = section.items.first(where: { RowKey.disk($0) == cursor }) {
                    disk.toggle(item)
                    return .handled
                }
            }
            return .ignored
        }
        let targets = cursorTargets
        guard !targets.isEmpty else { return .ignored }
        state.toggleSelection(targets.map(\.id))
        return .handled
    }

    /// Peels back one layer at a time: the search, then the selection, then closes the panel.
    private func escape() -> KeyPress.Result {
        if !state.search.isEmpty {
            state.search = ""
            return .handled
        }
        if !state.selection.isEmpty || cursor != nil {
            state.selection = []
            cursor = nil
            return .handled
        }
        return .ignored
    }

    private func killFromKeyboard() {
        if state.tab == .disk {
            freeButtonPressed()
        } else if !state.selected.isEmpty {
            state.killSelected()
        } else {
            state.kill(cursorTargets)
        }
    }

    /// Invisible buttons that exist for their shortcuts. A button keeps working while the search
    /// field has focus, which a key handler on the list would not.
    private var shortcuts: some View {
        Group {
            Button("Refresh", action: refresh)
                .keyboardShortcut("r")
            Button("Search") { searchFocused = true }
                .keyboardShortcut("f")
            Button("Processes") { state.tab = .processes }
                .keyboardShortcut("1")
            Button("Apps") { state.tab = .apps }
                .keyboardShortcut("2")
            Button("Ports") { state.tab = .ports }
                .keyboardShortcut("3")
            Button("Disk") { state.tab = .disk }
                .keyboardShortcut("4")
            // With text in the field, ⌘A and ⌘⌫ keep their text-editing meaning.
            Button("Select All") { state.selectAllListed() }
                .keyboardShortcut("a")
                .disabled(!state.search.isEmpty || state.tab == .disk)
            Button("Kill Selected") { killFromKeyboard() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(state.tab == .disk ? !state.search.isEmpty || diskSelected.isEmpty
                          : state.selected.isEmpty && cursorTargets.isEmpty)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// How the last kill went, in the footer's left slot until it times out or is dismissed.
struct NoticeView: View {
    let notice: Notice
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: notice.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(notice.kind == .success ? Color.green : Color.orange)
            Text(notice.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 11, weight: .medium))
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .help(notice.text)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

// Xcode canvas: open Package.swift in Xcode for instant visual iteration on the layout.
#Preview {
    MenuView().environmentObject(AppState.shared)
}
