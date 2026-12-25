import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class TopTabIndexLayoutTests: XCTestCase {
    private func layout(_ count: Int, width: CGFloat = 1100, height: CGFloat = 720) -> TopTabIndexLayout {
        TopTabIndexLayout(available: CGSize(width: width, height: height),
                          content: .init(today: count, bookmarks: true, favorites: 4, pinned: 3))
    }

    func testNaturalHeightAndFixedChromeAtMinimumWindowSize() {
        let nine = layout(9)
        XCTAssertEqual(nine.size, CGSize(width: 702, height: 473))
        XCTAssertEqual(nine.listHeight, 324)
        XCTAssertEqual(nine.leadingWidth, 242)
        XCTAssertFalse(nine.overflow)
        XCTAssertLessThan(layout(0).size.height, nine.size.height)
        let short = layout(46, width: 740, height: 420)
        XCTAssertTrue(short.compact)
        XCTAssertEqual(short.size.height, 420)
        XCTAssertEqual(short.header, 46)
        XCTAssertEqual(short.footer, 40)
        XCTAssertEqual(short.listHeight + short.header + short.footer + 21, short.size.height)
        XCTAssertEqual(short.todayY(0), 56)
        XCTAssertTrue(short.overflow)
        XCTAssertEqual(layout(46).size, CGSize(width: 1000, height: 509))
    }

    func testMarginsAndColumnOrderAcrossSizes() {
        for width: CGFloat in [540, 740, 760, 890, 900, 1100, 1440] {
            for count in [0, 1, 5, 9, 10, 11, 12, 19, 20, 21, 46, 101] {
                let result = layout(count, width: width)
                let columns = width >= 900 && count > 10 ? 2 : 1
                XCTAssertEqual(result.columns, columns)
                XCTAssertLessThanOrEqual(result.size.width, min(width, 1000))
                let consumed = CGFloat(columns) * result.columnWidth + CGFloat(columns - 1) * TopTabIndexLayout.gap
                XCTAssertEqual(result.size.width - result.leadingWidth - consumed, 20, accuracy: 0.001, "a scroll bar takes no room from the tabs")
                var slots = Set<Int>()
                for index in 0..<count {
                    let position = result.location(index)
                    XCTAssertTrue(slots.insert(position.row * columns + position.column).inserted)
                    XCTAssertLessThanOrEqual(result.todayY(index) + 36, result.documentHeight)
                }
            }
        }
    }

    func testPagesAreReadDownThenAcrossAndTheLastColumnClamps() {
        let result = layout(33)
        XCTAssertEqual(result.location(9).row, 9)
        XCTAssertEqual(result.location(10).column, 1)
        XCTAssertEqual(result.location(10).row, 0)
        XCTAssertEqual(result.location(20).row, 10)
        XCTAssertEqual(result.location(20).column, 0)
        XCTAssertEqual(result.horizontal(from: 8, by: 1, count: 33), 18)
        XCTAssertEqual(result.horizontal(from: 28, by: 1, count: 33), 32)
        XCTAssertEqual(result.horizontal(from: 32, by: -1, count: 33), 22)
        XCTAssertNil(result.horizontal(from: 1, by: -1, count: 33))
        XCTAssertNil(result.horizontal(from: 20, by: 1, count: 29))
        let tabs = Array(repeating: true, count: 33)
        XCTAssertEqual(result.numbers(at: 0, tabs: tabs), 1...20)
        XCTAssertEqual(result.numbers(at: result.documentHeight - result.listHeight, tabs: tabs)?.upperBound, 33)
        XCTAssertEqual(TopTabIndexLayout.reveal(432, offset: 0, viewport: 360, document: 720), 108)
        XCTAssertEqual(TopTabIndexLayout.reveal(108, offset: 100, viewport: 360, document: 720), 100)
    }

    func testTheScrollBarFitsBesideTheLists() {
        XCTAssertLessThanOrEqual(OrbitScrollerMetrics.thickness, TopTabIndexLayout.inset)
        XCTAssertFalse(layout(10).overflow)
        XCTAssertTrue(layout(12, width: 800).overflow)
        XCTAssertEqual(layout(10, width: 800).columnWidth, layout(12, width: 800).columnWidth)
    }

    func testTheRangeCountsWhatIsInViewAndSkipsHeadings() {
        let few = layout(22)
        XCTAssertEqual(few.numbers(at: 0, tabs: Array(repeating: true, count: 22)), 1...20)
        XCTAssertEqual(few.numbers(at: few.documentHeight - few.listHeight, tabs: Array(repeating: true, count: 22)), 3...22)
        let headed = layout(30)
        let tabs = (0..<30).map { $0 % 3 != 0 }
        XCTAssertEqual(headed.numbers(at: headed.documentHeight - headed.listHeight, tabs: tabs)?.upperBound, 20)
        XCTAssertNil(headed.numbers(at: 0, tabs: []))
    }

    func testTheCompactPlayerHasRoomWhetherOrNotTheBookmarksAreOpen() {
        func prefix(player: Bool, expanded: Bool) -> CGFloat {
            TopTabIndexLayout(available: CGSize(width: 740, height: 420), content: .init(today: 12, bookmarks: true, favorites: 4,
                              pinned: 3, player: player, expanded: expanded)).prefix
        }
        XCTAssertEqual(prefix(player: true, expanded: false) - prefix(player: false, expanded: false), 80)
        XCTAssertEqual(prefix(player: true, expanded: true) - prefix(player: false, expanded: true), 80)
    }

    func testFrozenSlotsPreserveScrollbarAndBothColumnsAfterClosing() {
        let original = layout(21)
        let snapshot = TopTabLayoutFreeze.Snapshot(width: original.size.width, columns: 2, scrollOffset: 36,
                                                  height: original.size.height, slots: 21, currentID: nil)
        let held = TopTabIndexLayout(available: CGSize(width: 1100, height: 720),
                                     content: .init(today: 9, bookmarks: true), frozen: snapshot)
        XCTAssertEqual(held.size, original.size)
        XCTAssertEqual(held.columnWidth, original.columnWidth)
        XCTAssertEqual(held.documentHeight, original.documentHeight)
        XCTAssertTrue(held.overflow)
        XCTAssertEqual(held.columns, 2)
        XCTAssertEqual(layout(9).columns, 1)
    }
}
