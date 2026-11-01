import SwiftUI

// MARK: - Apps tab

/// One tool, however many copies of it are running. Clicking selects every copy; the chevron
/// opens them up to deal with one at a time.
struct AppRow: View {
    let app: AppEntry
    @EnvironmentObject var state: AppState
    @State private var hovering = false
    @State private var expanded = false

    private var killableIds: [Int32] { app.killable.map(\.id) }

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
                    RowTitle(title: app.label, subtitle: subtitle, isProtected: app.isProtected)
                    PortList(ports: app.ports, exposed: app.exposedPorts)
                }
                .layoutPriority(1)

                Spacer(minLength: 4)
                GroupStats(cpu: app.cpu, rssMB: app.rssMB)

                // Taking out every window of your editor is not a one-click job: the instances
                // below can still be killed one at a time.
                if app.isProtected {
                    Color.clear.frame(width: 16, height: 16)
                } else {
                    KillButton(help: killHelp, hovering: hovering) { state.kill(app.killable) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .modifier(RowChrome(isSelected: isSelected, hovering: $hovering) {
                if app.isProtected {
                    withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                } else {
                    state.toggleSelection(killableIds)
                }
            })

            if expanded {
                VStack(spacing: 2) {
                    ForEach(app.instances) { group in
                        ProcessRow(group: group, nested: true)
                    }
                }
                .padding(.leading, 20)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var killHelp: String {
        let count = app.killable.count
        return count == 1 ? "Kill \(app.label)" : "Kill all \(count) \(app.label) instances"
    }
}

// MARK: - Ports tab

/// The port comes first and the owner second: this is the row you read when something says
/// "address already in use".
struct PortRow: View {
    let entry: PortEntry
    @EnvironmentObject var state: AppState
    @State private var hovering = false

    private var group: ProcGroup { entry.group }

    var body: some View {
        HStack(spacing: 8) {
            PortBadge(port: entry.port, exposed: false, large: true)
                .frame(width: 66, alignment: .leading)

            GroupIcon(group: group)

            VStack(alignment: .leading, spacing: 2) {
                RowTitle(title: group.label, subtitle: group.project, isProtected: group.isProtected)
                HStack(spacing: 3) {
                    Image(systemName: entry.isExposed ? "network" : "laptopcomputer")
                        .font(.system(size: 8))
                    Text(entry.isExposed ? "Open to your network" : "This Mac only")
                    Text("· PID \(String(group.id))")
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 10))
                .foregroundStyle(entry.isExposed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .help(entry.isExposed
                      ? "Other devices on your network can connect to this port"
                      : "Listens on localhost: only this Mac can connect")
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            Button {
                openPort(entry.port)
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help("Open http://localhost:\(entry.port)")

            // This tab lists everything, your editor included, so a stray click here must not be
            // able to close it. Protected entries are killed from Processes, with "Show all" on.
            if group.isProtected {
                Color.clear.frame(width: 16, height: 16)
            } else {
                KillButton(help: killHelp, hovering: hovering) { state.kill(group) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .modifier(RowChrome(isSelected: state.selection.contains(group.id), hovering: $hovering) {
            if !group.isProtected { state.toggleSelection(group.id) }
        })
    }

    private var killHelp: String {
        let others = group.ports.filter { $0 != entry.port }.map { ":\($0)" }.joined(separator: " ")
        let base = "Kill \(group.label) (PID \(group.id))"
        return others.isEmpty ? base : "\(base). Also closes \(others)"
    }
}
