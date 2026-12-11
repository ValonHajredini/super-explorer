import Foundation

/// Anything a feature adds to the app through the `AppRegistry`.
protocol Contribution {
    /// Unique within its contribution point (`"favorites"`, `"nav.back"`…). Also what tests and menus refer to.
    var id: String { get }
    /// Lower first. Ties keep registration order (features register in class-name order, so it is deterministic).
    var order: Int { get }
}

/// One contribution point: an ordered list of contributions of one kind.
final class ContributionList<C: Contribution> {
    private(set) var items: [C] = []
    private var sequence: [String: Int] = [:]
    private var counter = 0

    /// Called after the list changed (windows that already exist refresh themselves from it).
    var onChange: (() -> Void)?

    /// Add a contribution. A duplicate id is a bug in a feature: it asserts in debug and is ignored in release,
    /// unless `replacing` says the existing one may be replaced (a placeholder giving way to the real thing).
    func add(_ contribution: C, replacing canReplace: (C) -> Bool = { _ in false }) {
        if let i = items.firstIndex(where: { $0.id == contribution.id }) {
            if canReplace(items[i]) {
                items[i] = contribution
                onChange?()
            } else {
                assertionFailure("duplicate contribution id '\(contribution.id)'")
            }
            return
        }
        counter += 1
        sequence[contribution.id] = counter
        items.append(contribution)
        items.sort { a, b in
            a.order != b.order ? a.order < b.order : (sequence[a.id] ?? 0) < (sequence[b.id] ?? 0)
        }
        onChange?()
    }

    func remove(id: String) {
        items.removeAll { $0.id == id }
        onChange?()
    }

    subscript(id: String) -> C? { items.first { $0.id == id } }
}
