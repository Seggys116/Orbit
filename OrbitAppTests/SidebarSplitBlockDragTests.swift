// dragging any pane of a split in the sidebar moves the whole split, which stays one joined row

import XCTest
@testable import Orbit

@MainActor
final class SidebarSplitBlockDragTests: XCTestCase {

    private lazy var env: AppEnvironment = AppEnvironment.demo

    // a Space of its own, so the demo data's tabs are not in the lists
    private lazy var spaceID: SpaceID = env.createSpace(
        name: "Split Drag", icon: "circle", iconIsEmoji: false, theme: SpaceTheme(), profileID: env.createDefaultProfileIfNeeded()
    )

    private func openTabs(_ count: Int) -> [TabID] {
        (0..<count).map { env.store.openTab(url: URL(string: "https://t\($0).example.com")!, in: spaceID, activate: false) }
    }

    private var todayOrder: [TabID] { env.todayTabs(in: spaceID).map(\.id) }

    private func rowKinds() -> [String] {
        groupedSidebarRows(env.todayTabs(in: spaceID), splitGroup: env.splitGroup(for:)).map {
            switch $0 {
            case .single: return "single"
            case .split(_, let members): return "split\(members.count)"
            }
        }
    }

    private func dragPane(_ pane: TabID, after anchor: TabID? = nil, before: TabID? = nil) {
        let block = env.splitBlock(of: pane)
        if let anchor {
            env.placeTodayBlock(block, beside: anchor, after: true, unpinning: false, in: spaceID)
        } else if let before {
            env.placeTodayBlock(block, beside: before, after: false, unpinning: false, in: spaceID)
        }
    }

    func testDraggingASecondPaneDownMovesTheWholeSplitAndKeepsItOneRow() {
        let tabs = openTabs(5)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[1], tabs[2]], axis: .horizontal))
        XCTAssertEqual(rowKinds(), ["single", "split2", "single", "single"], "precondition: the pair shows as one row")

        dragPane(tabs[2], after: tabs[4])

        XCTAssertEqual(todayOrder, [tabs[0], tabs[3], tabs[4], tabs[1], tabs[2]])
        XCTAssertEqual(rowKinds(), ["single", "single", "single", "split2"], "the split came apart in the list")
    }

    func testDraggingAFirstPaneUpMovesTheWholeSplitAndKeepsItOneRow() {
        let tabs = openTabs(5)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[3], tabs[4]], axis: .horizontal))

        dragPane(tabs[3], before: tabs[0])

        XCTAssertEqual(todayOrder, [tabs[3], tabs[4], tabs[0], tabs[1], tabs[2]])
        XCTAssertEqual(rowKinds(), ["split2", "single", "single", "single"])
    }

    func testASplitDroppedBesideItsOwnNeighbourSwapsPlacesWithIt() {
        let tabs = openTabs(4)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[1], tabs[2]], axis: .horizontal))

        dragPane(tabs[1], after: tabs[3])
        XCTAssertEqual(todayOrder, [tabs[0], tabs[3], tabs[1], tabs[2]])

        dragPane(tabs[2], before: tabs[0])
        XCTAssertEqual(todayOrder, [tabs[1], tabs[2], tabs[0], tabs[3]])
        XCTAssertEqual(rowKinds(), ["split2", "single", "single"])
    }

    func testDroppingASplitOnItsOwnPaneChangesNothing() {
        let tabs = openTabs(3)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[0], tabs[1]], axis: .horizontal))
        let before = todayOrder

        dragPane(tabs[0], after: tabs[1])

        XCTAssertEqual(todayOrder, before)
    }

    func testAThreePaneSplitMovesWholeInItsOwnOrder() {
        let tabs = openTabs(5)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[0], tabs[1], tabs[2]], axis: .horizontal))

        dragPane(tabs[1], after: tabs[4])

        XCTAssertEqual(todayOrder, [tabs[3], tabs[4], tabs[0], tabs[1], tabs[2]], "dragging the middle pane reordered the split's panes")
        XCTAssertEqual(rowKinds(), ["single", "single", "split3"])
    }

    func testAPaneAlreadyPulledApartIsGatheredBackWhenItsSplitIsDragged() {
        let tabs = openTabs(5)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[1], tabs[2]], axis: .horizontal))
        env.moveTodayTab(tabs[2], toIndex: 4, in: spaceID)
        XCTAssertEqual(rowKinds(), ["single", "single", "single", "single", "single"], "precondition: the panes are apart")

        dragPane(tabs[1], after: tabs[4])

        XCTAssertEqual(rowKinds().last, "split2", "the dragged split did not come back together")
    }

    func testATabInNoSplitMovesAloneExactlyAsBefore() {
        let tabs = openTabs(4)

        dragPane(tabs[0], after: tabs[2])

        XCTAssertEqual(todayOrder, [tabs[1], tabs[2], tabs[0], tabs[3]])
    }

    func testAPinnedSplitMovesAsOneRow() {
        let tabs = openTabs(4)
        for tab in tabs { env.pinTab(tab, toParent: nil, atIndex: .max, in: spaceID) }
        XCTAssertNotNil(env.store.createSplit(with: [tabs[0], tabs[1]], axis: .horizontal))
        func order() -> [UUID] { env.pinnedNodes(in: spaceID).map(\.id) }
        XCTAssertEqual(order(), tabs, "precondition: all four are pinned in order")

        env.placePinnedBlock(env.splitBlock(of: tabs[1]), at: .after(tabs[3]), pinning: false, in: spaceID)

        XCTAssertEqual(order(), [tabs[2], tabs[3], tabs[0], tabs[1]])
        let rows = groupedSidebarRows(env.pinnedNodes(in: spaceID), tab: env.tab, splitGroup: env.splitGroup(for:))
        guard case .split(_, let members)? = rows.last else { return XCTFail("the pinned split did not stay one row") }
        XCTAssertEqual(members.map(\.id), [tabs[0], tabs[1]])
    }

    func testATodaySplitDraggedIntoPinnedPinsEveryPane() {
        let tabs = openTabs(4)
        env.pinTab(tabs[3], toParent: nil, atIndex: .max, in: spaceID)
        XCTAssertNotNil(env.store.createSplit(with: [tabs[0], tabs[1]], axis: .horizontal))

        env.placePinnedBlock(env.splitBlock(of: tabs[1]), at: .after(tabs[3]), pinning: true, in: spaceID)

        XCTAssertEqual(env.pinnedNodes(in: spaceID).map(\.id), [tabs[3], tabs[0], tabs[1]])
        XCTAssertEqual(env.tab(tabs[0])?.section, .pinned)
        XCTAssertEqual(env.tab(tabs[1])?.section, .pinned)
    }
}
