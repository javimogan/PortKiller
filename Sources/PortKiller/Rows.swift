import SwiftUI

/// The row the arrow keys are on, so each row can draw itself as the keyboard target.
private struct KeyboardCursorKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var keyboardCursor: String? {
        get { self[KeyboardCursorKey.self] }
        set { self[KeyboardCursorKey.self] = newValue }
    }
}

/// Stable identifiers for the rows of every tab, shared by the list and the keyboard cursor.
enum RowKey {
    static func process(_ group: ProcGroup) -> String { "p\(group.id)" }
    static func app(_ app: AppEntry) -> String { "a\(app.label)" }
    static func disk(_ category: DiskCategory) -> String { "c\(category.id)" }
    static func disk(_ item: DiskItem) -> String { "d\(item.id)" }
    static func port(_ entry: PortEntry) -> String { "n\(entry.id)" }
}

// MARK: - Processes tab

struct ProcessRow: View {
    let group: ProcGroup
    /// Inside an Apps row, where the name and icon are already on the line above.
    var nested = false
    @EnvironmentObject var state: AppState
    @Environment(\.keyboardCursor) private var cursor
    @State private var hovering = false
    @State private var expanded = false

    private var isStopping: Bool { state.terminating.contains(group.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DisclosureChevron(expanded: $expanded, what: "details")

                if !nested { GroupIcon(group: group) }

                VStack(alignment: .leading, spacing: 4) {
                    if nested {
                        RowTitle(title: group.project ?? "PID \(group.id)", subtitle: nil,
                                 isProtected: group.isProtected, group: group)
                    } else {
                        RowTitle(title: group.label, subtitle: group.project,
                                 isProtected: group.isProtected, group: group)
                    }
                    PortList(ports: group.ports, exposed: group.exposedPorts, http: group.speaksHTTP)
                }
                .layoutPriority(1)

                Spacer(minLength: 4)
                GroupStats(cpu: group.cpu, rssMB: group.rssMB)

                if isStopping {
                    StoppingIndicator()
                } else {
                    KillButton(help: "Kill \(group.label) (PID \(group.id))", hovering: hovering) {
                        state.kill(group)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)

            if expanded {
                GroupDetails(group: group)
                    .padding(.leading, nested ? 30 : 54)
                    .padding(.trailing, 10)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .modifier(RowChrome(isSelected: state.selection.contains(group.id),
                            isCursor: !nested && cursor == RowKey.process(group),
                            isStopping: isStopping,
                            hovering: $hovering) {
            state.toggleSelection(group.id)
        })
        .contextMenu { RowActions(group: group, canKill: true) }
        .id(RowKey.process(group))
    }
}

// MARK: - Apps tab

/// One tool, however many copies of it are running. Clicking selects every copy; the chevron
/// opens them up to deal with one at a time.
struct AppRow: View {
    let app: AppEntry
    @EnvironmentObject var state: AppState
    @Environment(\.keyboardCursor) private var cursor
    @State private var hovering = false
    @State private var expanded = false

    private var killableIds: [Int32] { app.killable.map(\.id) }
    private var isStopping: Bool { !killableIds.isEmpty && killableIds.allSatisfy(state.terminating.contains) }

    private var isSelected: Bool {
        !killableIds.isEmpty && killableIds.allSatisfy(state.selection.contains)
    }

    private var subtitle: String? {
        app.instances.count > 1 ? "\(app.instances.count) instances" : app.instances[0].project
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                DisclosureChevron(expanded: $expanded, what: "instances")
                GroupIcon(group: app.instances[0])

                VStack(alignment: .leading, spacing: 4) {
                    RowTitle(title: app.label, subtitle: subtitle, isProtected: app.isProtected,
                             group: app.instances.count == 1 ? app.instances[0] : nil)
                    PortList(ports: app.ports, exposed: app.exposedPorts, http: app.instances[0].speaksHTTP)
                }
                .layoutPriority(1)

                Spacer(minLength: 4)
                GroupStats(cpu: app.cpu, rssMB: app.rssMB)

                // Taking out every window of your editor is not a one-click job: the instances
                // below can still be killed one at a time.
                if isStopping {
                    StoppingIndicator()
                } else if app.isProtected {
                    Color.clear.frame(width: 18, height: 18)
                } else {
                    KillButton(help: killHelp, hovering: hovering) { state.kill(app.killable) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .modifier(RowChrome(isSelected: isSelected,
                                isCursor: cursor == RowKey.app(app),
                                isStopping: isStopping,
                                hovering: $hovering) {
                if app.isProtected {
                    withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                } else {
                    state.toggleSelection(killableIds)
                }
            })
            .contextMenu {
                if app.instances.count == 1 {
                    RowActions(group: app.instances[0], canKill: !app.isProtected)
                } else if !app.isProtected {
                    Button(killHelp) { state.kill(app.killable) }
                    Button("Force Kill All") { state.kill(app.killable, force: true) }
                }
            }

            if expanded {
                VStack(spacing: 2) {
                    ForEach(app.instances) { group in
                        ProcessRow(group: group, nested: true)
                    }
                }
                .padding(.leading, 22)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .id(RowKey.app(app))
    }

    private var killHelp: String {
        let count = app.killable.count
        return count == 1 ? "Kill \(app.label)" : "Kill All \(count) \(app.label) Instances"
    }
}

// MARK: - Ports tab

/// The port comes first and the owner second: this is the row you read when something says
/// "address already in use".
struct PortRow: View {
    let entry: PortEntry
    @EnvironmentObject var state: AppState
    @Environment(\.keyboardCursor) private var cursor
    @State private var hovering = false

    private var group: ProcGroup { entry.group }
    private var isStopping: Bool { state.terminating.contains(group.id) }

    var body: some View {
        HStack(spacing: 8) {
            PortBadge(port: entry.port, exposed: false, http: group.speaksHTTP, large: true)
                .frame(width: 72, alignment: .leading)

            GroupIcon(group: group)

            VStack(alignment: .leading, spacing: 3) {
                RowTitle(title: group.label, subtitle: group.project, isProtected: group.isProtected,
                         group: group)
                HStack(spacing: 4) {
                    Label(entry.isExposed ? "Open to your network" : "This Mac only",
                          systemImage: entry.isExposed ? "network" : "laptopcomputer")
                        .labelStyle(CompactLabelStyle())
                        .foregroundStyle(entry.isExposed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    Text("· PID \(String(group.id))")
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 11))
                .help(entry.isExposed
                      ? "Other devices on your network can connect to this port"
                      : "Listens on localhost: only this Mac can connect")
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            if group.speaksHTTP {
                Button {
                    openPort(entry.port)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Open http://localhost:\(entry.port)")
                .accessibilityLabel("Open in browser")
            }

            // This tab lists everything, your editor included, so a stray click here must not be
            // able to close it. Protected entries are killed from Processes, with "Show all" on.
            if isStopping {
                StoppingIndicator()
            } else if group.isProtected {
                Color.clear.frame(width: 18, height: 18)
            } else {
                KillButton(help: killHelp, hovering: hovering) { state.kill(group) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .modifier(RowChrome(isSelected: state.selection.contains(group.id),
                            isCursor: cursor == RowKey.port(entry),
                            isStopping: isStopping,
                            hovering: $hovering) {
            if !group.isProtected { state.toggleSelection(group.id) }
        })
        .contextMenu { RowActions(group: group, canKill: !group.isProtected, port: entry.port) }
        .id(RowKey.port(entry))
    }

    private var killHelp: String {
        let others = group.ports.filter { $0 != entry.port }.map { ":\($0)" }.joined(separator: " ")
        let base = "Kill \(group.label) (PID \(group.id))"
        return others.isEmpty ? base : "\(base). Also closes \(others)"
    }
}

// MARK: - Row parts

/// Right-click menu: everything you'd otherwise open a terminal for.
struct RowActions: View {
    let group: ProcGroup
    let canKill: Bool
    /// On the Ports tab, the one port the row is about.
    var port: Int?
    @EnvironmentObject var state: AppState

    private var ports: [Int] { port.map { [$0] } ?? Array(group.ports.prefix(6)) }

    var body: some View {
        if !ports.isEmpty {
            if group.speaksHTTP {
                ForEach(ports, id: \.self) { port in
                    Button("Open localhost:\(String(port))") { openPort(port) }
                }
            }
            ForEach(ports, id: \.self) { port in
                Button("Copy localhost:\(String(port))") { copyToPasteboard("localhost:\(port)") }
            }
            Divider()
        }
        Button("Copy PID") { copyToPasteboard(String(group.id)) }
        Button("Copy Command") { copyToPasteboard(group.command) }
        if let cwd = group.cwd {
            Divider()
            Button("Show Folder in Finder") { revealInFinder(cwd) }
            Button("Open Folder in Terminal") { openInTerminal(cwd) }
        }
        if canKill && !state.terminating.contains(group.id) {
            Divider()
            Button("Kill \(group.label)") { state.kill(group) }
            Button("Force Kill") { state.kill(group, force: true) }
        }
    }
}

/// Hover, selection, keyboard and "stopping" looks, shared by the rows of every tab.
struct RowChrome: ViewModifier {
    let isSelected: Bool
    var isCursor = false
    var isStopping = false
    @Binding var hovering: Bool
    let action: () -> Void

    private var background: Color {
        if isSelected { return Color.accentColor.opacity(0.16) }
        return hovering || isCursor ? Color.primary.opacity(0.06) : .clear
    }

    private var border: Color {
        if isSelected { return Color.accentColor.opacity(0.55) }
        return isCursor ? Color.primary.opacity(0.22) : .clear
    }

    func body(content: Content) -> some View {
        content
            .opacity(isStopping ? 0.5 : 1)
            .background(background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(border, lineWidth: 1))
            // Without an explicit shape the empty space and the Spacer aren't hit-tested, so hover
            // only fires over the text itself.
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .onHover { hovering = $0 }
            .pointerCursor()
            .onTapGesture { if !isStopping { action() } }
            .allowsHitTesting(!isStopping)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction(named: isSelected ? "Deselect" : "Select") { action() }
    }
}

struct RowTitle: View {
    let title: String
    let subtitle: String?
    let isProtected: Bool
    /// Supplies the uptime; nil where a row stands for several processes.
    var group: ProcGroup?

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if isProtected {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .help("Protected: your editor, Claude, or PortKiller itself")
                    .accessibilityLabel("Protected")
            }
            // A server that has been up for days is the one you forgot about.
            if let group, group.isStale, let uptime = group.uptime {
                Label(shortDuration(uptime), systemImage: "clock")
                    .labelStyle(CompactLabelStyle())
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
                    .help("Running for \(longDuration(uptime))")
                    .accessibilityLabel("Running for \(longDuration(uptime))")
            }
        }
    }
}

/// Icon and text closer together than the default label, sized to sit inside a line of text.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

struct PortList: View {
    let ports: [Int]
    let exposed: Set<Int>
    var http = true

    var body: some View {
        if ports.isEmpty {
            Text("No open ports")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        } else {
            FlowLayout(spacing: 4) {
                ForEach(ports, id: \.self) { port in
                    PortBadge(port: port, exposed: exposed.contains(port), http: http)
                }
            }
        }
    }
}

/// Stacked and right-aligned, so the numbers line up down the list and can be compared at a glance.
struct GroupStats: View {
    let cpu: Double
    let rssMB: Double

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(String(format: "%.0f%%", cpu))
                .foregroundStyle(cpuTint(cpu))
            Text(memorySize(rssMB))
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11, design: .rounded))
        .monospacedDigit()
        .frame(minWidth: 50, alignment: .trailing)
        .help("\(String(format: "%.0f%%", cpu)) CPU, \(memoryText(rssMB)) of memory")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(String(format: "%.0f", cpu)) percent CPU, \(memorySize(rssMB)) of memory")
    }
}

/// Everything a row knows but has no room to show.
struct GroupDetails: View {
    let group: ProcGroup

    private var processText: String {
        switch group.childCount {
        case 0: "PID \(group.id)"
        case 1: "PID \(group.id), 1 child process killed along with it"
        default: "PID \(group.id), \(group.childCount) child processes killed along with it"
        }
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 5) {
            GridRow {
                caption("Process")
                Text(processText)
            }
            if let started = group.startedAt, let uptime = group.uptime {
                GridRow {
                    caption("Running")
                    Text("\(longDuration(uptime)), since \(startedText(started))")
                }
            }
            if let cwd = group.cwd {
                GridRow {
                    caption("Folder")
                    Button {
                        revealInFinder(cwd)
                    } label: {
                        Text(cwd)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .underline(false)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Show in Finder")
                }
            }
            GridRow {
                caption("Command")
                HStack(alignment: .top, spacing: 6) {
                    Text(group.command)
                        .textSelection(.enabled)
                        .lineLimit(4)
                    Spacer(minLength: 0)
                    Button {
                        copyToPasteboard(group.command)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Copy command")
                    .accessibilityLabel("Copy command")
                }
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.secondary)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.tertiary)
            .gridColumnAlignment(.trailing)
    }
}
