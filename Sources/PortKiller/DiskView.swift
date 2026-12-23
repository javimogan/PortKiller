import SwiftUI

/// Free space and what this tab could add to it, above the list.
struct DiskSummary: View {
    @ObservedObject var disk: DiskState

    private var found: Int64 { disk.items.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        HStack(spacing: 6) {
            if let volume = disk.volume {
                Text("\(diskSize(volume.free)) free")
                    .fontWeight(.semibold)
                    .foregroundStyle(Double(volume.free) < Double(volume.total) * 0.1 ? Color.orange : Color.primary)
                Text("of \(diskSize(volume.total))")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if disk.isScanning {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
                Text(disk.progress.total == 0 ? "Looking…" : "Measuring \(disk.progress.done) of \(disk.progress.total)")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(diskSize(found)) found")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct DiskCategoryRow: View {
    let section: DiskState.Section
    @ObservedObject var disk: DiskState
    @Environment(\.keyboardCursor) private var cursor
    @State private var hovering = false

    private var chosen: [DiskItem] { section.items.filter { disk.selection.contains($0.id) } }

    private var mark: SelectionMark.State {
        if chosen.isEmpty { return .off }
        return chosen.count == section.available.count ? .on : .some
    }

    private var subtitle: String {
        guard !chosen.isEmpty else { return section.category.blurb }
        let bytes = diskSize(chosen.reduce(0) { $0 + $1.bytes })
        return "\(chosen.count) of \(section.items.count) selected · \(bytes)"
    }

    var body: some View {
        HStack(spacing: 8) {
            DisclosureChevron(expanded: Binding(
                get: { disk.expanded.contains(section.category) },
                set: { if $0 { disk.expanded.insert(section.category) } else { disk.expanded.remove(section.category) } }
            ), what: "what's inside")
            SelectionMark(state: mark)
            Image(systemName: section.category.icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(section.category.title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Text(diskSize(section.bytes))
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .modifier(RowChrome(isSelected: false, isCursor: cursor == RowKey.disk(section.category),
                            hovering: $hovering) { disk.toggle(section) })
        .id(RowKey.disk(section.category))
    }
}

struct DiskItemRow: View {
    let item: DiskItem
    @ObservedObject var disk: DiskState
    @Environment(\.keyboardCursor) private var cursor
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if item.busy == nil {
                SelectionMark(state: disk.selection.contains(item.id) ? .on : .off)
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                    if let warning = item.warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                            .help(warning)
                            .accessibilityLabel(warning)
                    }
                }
                Text(item.busy.map { "\($0) · \(item.detail)" } ?? item.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(diskSize(item.bytes))
                if let used = item.lastUsed {
                    Text("\(shortDuration(Date().timeIntervalSince(used))) ago")
                        .foregroundStyle(.tertiary)
                        .help("Last used \(startedText(used))")
                }
            }
            .font(.system(size: 11, design: .rounded))
            .monospacedDigit()
            .fixedSize()
        }
        .opacity(item.busy == nil ? 1 : 0.6)
        .padding(.leading, 30)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .modifier(RowChrome(isSelected: false, isCursor: cursor == RowKey.disk(item),
                            hovering: $hovering) { disk.toggle(item) })
        .help(item.warning ?? item.paths.joined(separator: "\n"))
        .contextMenu {
            if let path = item.paths.first {
                Button("Show in Finder") { revealInFinder(path) }
                Button("Copy Path") { copyToPasteboard(path) }
            }
        }
        .id(RowKey.disk(item))
    }
}

/// A checkbox to look at: the whole row is the button.
struct SelectionMark: View {
    enum State { case off, some, on }
    let state: State

    var body: some View {
        Image(systemName: state == .on ? "checkmark.square.fill" : state == .some ? "minus.square.fill" : "square")
            .font(.system(size: 14))
            .foregroundStyle(state == .off ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
            .frame(width: 14)
            .accessibilityLabel(state == .on ? "Selected" : state == .some ? "Partly selected" : "Not selected")
    }
}
