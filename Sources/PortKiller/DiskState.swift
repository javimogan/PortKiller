import SwiftUI

/// The Disk tab's state. Apart from `AppState` because it lives at another pace: a scan takes
/// seconds and is worth keeping, where the process list is thrown away every three.
@MainActor
final class DiskState: ObservableObject {
    static let shared = DiskState()

    @Published private(set) var items: [DiskItem] = []
    @Published private(set) var isScanning = false
    @Published private(set) var progress: (done: Int, total: Int) = (0, 0)
    /// What is being deleted right now, "3 of 12".
    @Published private(set) var cleaning: (done: Int, total: Int)?
    @Published private(set) var volume: (free: Int64, total: Int64)?
    @Published var selection: Set<String> = []
    @Published var expanded: Set<DiskCategory> = []

    private var scannedAt: Date?

    struct Section: Identifiable {
        let category: DiskCategory
        let items: [DiskItem]
        var id: String { category.id }
        var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
        var available: [DiskItem] { items.filter { $0.busy == nil } }
    }

    // MARK: - What's listed

    /// Biggest first, but only once everything is measured: rows that move can't be clicked.
    func sections(matching search: String) -> [Section] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let found = items.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.detail.lowercased().contains(query)
                || $0.category.title.lowercased().contains(query)
        }
        let groups = Dictionary(grouping: found, by: \.category)
        let sections = DiskCategory.allCases.compactMap { category in
            groups[category].map { Section(category: category, items: $0.sorted { ($1.bytes, $0.id) < ($0.bytes, $1.id) }) }
        }
        return isScanning ? sections : sections.sorted { $0.bytes > $1.bytes }
    }

    /// Only what the search leaves on screen: nothing gets deleted from behind it.
    func selected(matching search: String) -> [DiskItem] {
        sections(matching: search).flatMap(\.items).filter { selection.contains($0.id) && $0.busy == nil }
    }

    // MARK: - Selection

    func toggle(_ item: DiskItem) {
        guard item.busy == nil, cleaning == nil else { return }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    /// A whole category in one click leaves out whatever would lose data: that takes a click of
    /// its own, unless there is nothing else in it to select.
    func toggle(_ section: Section) {
        guard cleaning == nil else { return }
        let ids = section.items.map(\.id)
        if !selection.isDisjoint(with: ids) {
            selection.subtract(ids)
        } else {
            let harmless = section.available.filter { $0.warning == nil }
            if harmless.isEmpty { expanded.insert(section.category) }
            selection.formUnion(harmless.map(\.id))
        }
    }

    // MARK: - Scanning

    /// Opening the tab reuses a recent scan; the refresh button always reads the disk again.
    func scanIfNeeded() {
        volume = Demo.isEnabled ? Demo.volume : DiskScanner.volume()
        if let scannedAt, Date().timeIntervalSince(scannedAt) < 600 { return }
        scan()
    }

    func scan() {
        guard !isScanning, cleaning == nil else { return }
        items = []
        selection = []
        progress = (0, 0)
        if Demo.isEnabled {
            items = Demo.diskItems
            selection = Set(items.filter(\.recommended).map(\.id))
            scannedAt = Date()
            return
        }
        isScanning = true
        Task {
            for await event in DiskScanner.scan() {
                switch event {
                case .total(let count): progress.total = count
                case .measured(let item):
                    progress.done += 1
                    guard item.bytes >= DiskScanner.minimumBytes else { continue }
                    items.append(item)
                    if item.recommended && item.busy == nil { selection.insert(item.id) }
                }
            }
            volume = DiskScanner.volume()
            scannedAt = Date()
            isScanning = false
        }
    }

    // MARK: - Deleting

    func clean(_ targets: [DiskItem]) {
        guard !isScanning, cleaning == nil, !targets.isEmpty else { return }
        cleaning = (0, targets.count)
        Task {
            var freed: Int64 = 0
            var failures: [DiskCleaner.Failure] = []
            for (index, item) in targets.enumerated() {
                cleaning = (index + 1, targets.count)
                let (failure, left) = await Task.detached(priority: .userInitiated) {
                    let failure = DiskCleaner.clean(item)
                    // A delete that fails halfway still freed something.
                    let left = failure == nil ? 0
                        : item.paths.isEmpty ? item.bytes
                        : item.paths.reduce(0) { $0 + DiskScanner.allocatedSize($1) }
                    return (failure, left)
                }.value
                freed += max(0, item.bytes - left)
                selection.remove(item.id)
                guard let position = items.firstIndex(where: { $0.id == item.id }) else { continue }
                if let failure {
                    failures.append(failure)
                    items[position].bytes = left
                    if case .busy(let reason) = failure { items[position].busy = reason }
                } else {
                    items.remove(at: position)
                }
            }
            if !Demo.isEnabled { volume = DiskScanner.volume() }
            cleaning = nil
            if let first = failures.first {
                AppState.shared.show(.failure, "Freed \(diskSize(freed)) · \(failures.count) left: \(first.text)")
            } else {
                AppState.shared.show(.success, "Freed \(diskSize(freed))")
            }
        }
    }
}
