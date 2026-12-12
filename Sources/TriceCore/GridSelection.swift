import Foundation

/// How clicks and the arrow keys change what is selected in the grid, as in a list or in Finder: a
/// click selects one item, ⌘-click adds or takes one away, ⇧-click selects from the last item
/// clicked to this one; the arrows move to the neighbouring item, row by row for ↑ and ↓, and with
/// ⇧ they extend the selection. The grid lays `order` out in rows of `columns` items.
public struct GridSelection: Equatable, Sendable {
    public enum Direction: Sendable { case up, down, left, right }

    public private(set) var selected: Set<UUID>
    /// Where ⇧-click and ⇧ with an arrow extend from: the item last clicked without ⇧.
    public private(set) var anchor: UUID?
    /// Where the arrow keys move from: the item last clicked or moved to.
    public private(set) var focus: UUID?

    public init(selected: Set<UUID> = [], anchor: UUID? = nil, focus: UUID? = nil) {
        self.selected = selected
        self.anchor = anchor
        self.focus = focus
    }

    /// A click on `id`, with ⌘ (`toggling`) or ⇧ (`extending`) held or neither.
    public mutating func click(_ id: UUID, toggling: Bool = false, extending: Bool = false, in order: [UUID]) {
        if extending, let from = anchor ?? selectedFirst(in: order), let range = range(from, id, in: order) {
            selected = toggling ? selected.union(range) : range
            focus = id
            return
        }
        if toggling {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        } else {
            selected = [id]
        }
        anchor = id
        focus = id
    }

    /// An arrow key: the item next to the one last moved to or clicked becomes the selection, or
    /// with `extending` the selection reaches from the anchor to it. With nothing selected the first
    /// item is. At an edge of the grid nothing moves, except that ↓ from the row above a shorter
    /// last row goes to the last item.
    public mutating func move(_ direction: Direction, columns: Int, extending: Bool = false, in order: [UUID]) {
        guard !order.isEmpty else { return }
        let columns = max(1, columns)
        guard let from = focus.flatMap({ order.firstIndex(of: $0) }) ?? selectedFirst(in: order).flatMap({ order.firstIndex(of: $0) }) else {
            selected = [order[0]]
            anchor = order[0]
            focus = order[0]
            return
        }
        var target = from
        switch direction {
        case .left: target = from % columns == 0 ? from : from - 1
        case .right: target = from + 1 < order.count && (from + 1) % columns != 0 ? from + 1 : from
        case .up: target = from - columns >= 0 ? from - columns : from
        case .down:
            if from + columns < order.count {
                target = from + columns
            } else if from / columns < (order.count - 1) / columns {
                target = order.count - 1
            }
        }
        let id = order[target]
        let start = anchor ?? order[from]
        if extending, let range = range(start, id, in: order) {
            selected = range
            anchor = start
        } else {
            selected = [id]
            anchor = id
        }
        focus = id
    }

    /// ⌘A: every item.
    public mutating func selectAll(_ order: [UUID]) {
        selected = Set(order)
        if focus == nil || !order.contains(focus!) { focus = order.first }
        if anchor == nil || !order.contains(anchor!) { anchor = order.first }
    }

    /// Takes the selection from outside, such as the list's or a reveal, keeping the anchor and the
    /// place the arrows move from when they are still selected.
    public mutating func adopt(_ selection: Set<UUID>) {
        guard selection != selected else { return }
        selected = selection
        if let focus, !selection.contains(focus) { self.focus = nil }
        if let anchor, !selection.contains(anchor) { self.anchor = nil }
    }

    private func selectedFirst(in order: [UUID]) -> UUID? {
        order.first { selected.contains($0) }
    }

    /// The items from `start` to `end`, both included, in `order`.
    private func range(_ start: UUID, _ end: UUID, in order: [UUID]) -> Set<UUID>? {
        guard let first = order.firstIndex(of: start), let last = order.firstIndex(of: end) else { return nil }
        return Set(order[min(first, last)...max(first, last)])
    }
}
