import Foundation
import Testing
@testable import TriceCore

/// Selecting in the grid (#9, P2-11) as in a list or Finder: a click selects, ⌘-click adds or takes
/// away, ⇧-click selects a range; the arrows move by item and by row, ⇧ extending.
@Suite struct GridSelectionTests {
    /// Ten items in rows of four:
    ///  0 1 2 3
    ///  4 5 6 7
    ///  8 9
    private let order = (0..<10).map { _ in UUID() }

    private func ids(_ indices: Int...) -> Set<UUID> { Set(indices.map { order[$0] }) }

    @Test func clicksSelectAsInAList() {
        var selection = GridSelection()
        selection.click(order[1], in: order)
        #expect(selection.selected == ids(1))
        selection.click(order[6], toggling: true, in: order)
        #expect(selection.selected == ids(1, 6), "⌘-click adds")
        selection.click(order[1], toggling: true, in: order)
        #expect(selection.selected == ids(6), "and takes away")
        selection.click(order[2], in: order)
        selection.click(order[5], extending: true, in: order)
        #expect(selection.selected == ids(2, 3, 4, 5), "⇧-click: from the last item clicked")
        selection.click(order[0], extending: true, in: order)
        #expect(selection.selected == ids(0, 1, 2), "from the same item, the other way")
        selection.click(order[9], in: order)
        #expect(selection.selected == ids(9), "a plain click selects one")
    }

    @Test func theArrowsMoveByItemAndByRow() {
        var selection = GridSelection()
        selection.move(.right, columns: 4, in: order)
        #expect(selection.selected == ids(0), "with nothing selected, the first item")
        selection.move(.right, columns: 4, in: order)
        #expect(selection.selected == ids(1))
        selection.move(.down, columns: 4, in: order)
        #expect(selection.selected == ids(5))
        selection.move(.down, columns: 4, in: order)
        #expect(selection.selected == ids(9))
        selection.move(.down, columns: 4, in: order)
        #expect(selection.selected == ids(9), "the last row stays")
        selection.move(.up, columns: 4, in: order)
        selection.move(.up, columns: 4, in: order)
        selection.move(.up, columns: 4, in: order)
        #expect(selection.selected == ids(1), "the first row stays")
        selection.move(.left, columns: 4, in: order)
        selection.move(.left, columns: 4, in: order)
        #expect(selection.selected == ids(0), "the start of a row stays")
        selection.click(order[3], in: order)
        selection.move(.right, columns: 4, in: order)
        #expect(selection.selected == ids(3), "so does its end")
        selection.click(order[6], in: order)
        selection.move(.down, columns: 4, in: order)
        #expect(selection.selected == ids(9), "↓ over the shorter last row goes to the last item")
    }

    @Test func withShiftTheArrowsExtend() {
        var selection = GridSelection()
        selection.click(order[5], in: order)
        selection.move(.right, columns: 4, extending: true, in: order)
        #expect(selection.selected == ids(5, 6))
        selection.move(.down, columns: 4, extending: true, in: order)
        #expect(selection.selected == ids(5, 6, 7, 8, 9))
        selection.move(.up, columns: 4, extending: true, in: order)
        selection.move(.up, columns: 4, extending: true, in: order)
        #expect(selection.selected == ids(1, 2, 3, 4, 5), "back over the anchor, the other way")
        selection.move(.left, columns: 4, in: order)
        #expect(selection.selected == ids(0), "without ⇧ one item again")
    }

    @Test func selectAllAndASelectionFromOutside() {
        var selection = GridSelection()
        selection.selectAll(order)
        #expect(selection.selected == Set(order))
        selection.adopt(ids(7))
        #expect(selection.selected == ids(7))
        selection.move(.left, columns: 4, in: order)
        #expect(selection.selected == ids(6), "the arrows go on from what is selected")
        selection.move(.down, columns: 1, in: [])
        #expect(selection.selected == ids(6), "an empty grid changes nothing")
    }
}
