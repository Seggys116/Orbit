// a tab opened in the background from a page goes right after the tab it came from, not to the bottom of the list, and a run of them keeps the order it was opened in

import XCTest

@MainActor
final class BackgroundTabPlacementTests: XCTestCase {

    private var scratchDirectory: URL!

    override func setUp() {
        super.setUp()
        scratchDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitTests-BackgroundTabPlacement-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let scratchDirectory { try? FileManager.default.removeItem(at: scratchDirectory) }
        scratchDirectory = nil
        super.tearDown()
    }

    private func url(_ name: String) -> URL { URL(string: "https://\(name).example.com")! }

    // a space holding exactly a, b, c, with a the one on screen
    private func makeStore() -> (store: BrowserStore, space: SpaceID, a: TabID, b: TabID, c: TabID) {
        let store = BrowserStore(stateStore: StateStore(rootDirectory: scratchDirectory), autoArchiveInterval: nil)
        let space = store.createSpace(name: "Placement")
        let a = store.openTab(url: url("a"), in: space)
        let b = store.openTab(url: url("b"), in: space, activate: false)
        let c = store.openTab(url: url("c"), in: space, activate: false)
        return (store, space, a, b, c)
    }

    private func today(_ store: BrowserStore, _ space: SpaceID) -> [TabID] { store.space(space)?.today ?? [] }

    func testABackgroundTabOpenedFromAPageGoesRightAfterIt() {
        let s = makeStore()
        let new = s.store.openTab(url: url("n"), in: s.space, activate: false, openedFrom: s.a)
        XCTAssertEqual(today(s.store, s.space), [s.a, new, s.b, s.c])
    }

    func testItFollowsTheTabItCameFromNotTheActiveOne() {
        let s = makeStore()
        let new = s.store.openTab(url: url("n"), in: s.space, activate: false, openedFrom: s.b)
        XCTAssertEqual(today(s.store, s.space), [s.a, s.b, new, s.c])
    }

    func testARunOfMiddleClicksKeepsTheOrderItWasMadeIn() {
        let s = makeStore()
        let one = s.store.openTab(url: url("1"), in: s.space, activate: false, openedFrom: s.a)
        let two = s.store.openTab(url: url("2"), in: s.space, activate: false, openedFrom: s.a)
        let three = s.store.openTab(url: url("3"), in: s.space, activate: false, openedFrom: s.a)
        XCTAssertEqual(today(s.store, s.space), [s.a, one, two, three, s.b, s.c])
    }

    func testClosingTheLastOneStartsTheRunAgainRightAfterTheOpener() {
        let s = makeStore()
        let one = s.store.openTab(url: url("1"), in: s.space, activate: false, openedFrom: s.a)
        s.store.closeTab(one)
        let two = s.store.openTab(url: url("2"), in: s.space, activate: false, openedFrom: s.a)
        XCTAssertEqual(today(s.store, s.space), [s.a, two, s.b, s.c])
    }

    func testAnOpenerInASplitGetsItsTabAfterTheLastPaneSoTheSplitStaysOneRow() throws {
        let s = makeStore()
        XCTAssertNotNil(s.store.createSplit(with: [s.a, s.b]))
        let order = today(s.store, s.space)
        let new = s.store.openTab(url: url("n"), in: s.space, activate: false, openedFrom: s.a)
        let after = today(s.store, s.space)
        let lastPane = try XCTUnwrap(order.firstIndex(of: s.a == order[0] ? s.b : s.a))
        _ = lastPane
        let paneIndices = [s.a, s.b].compactMap { after.firstIndex(of: $0) }
        XCTAssertEqual(after.firstIndex(of: new), (paneIndices.max() ?? 0) + 1, "the new tab must sit after the whole split: \(after)")
    }

    func testAPinnedOpenerPutsItsTabAtTheTopOfToday() {
        let s = makeStore()
        let pinned = s.store.openTab(url: url("pinned"), in: s.space, section: .pinned, activate: false)
        let new = s.store.openTab(url: url("n"), in: s.space, activate: false, openedFrom: pinned)
        XCTAssertEqual(today(s.store, s.space), [new, s.a, s.b, s.c])
    }

    func testOtherBackgroundOpensStillGoToTheEnd() {
        let s = makeStore()
        let restored = s.store.openTab(url: url("restored"), in: s.space, activate: false)
        XCTAssertEqual(today(s.store, s.space), [s.a, s.b, s.c, restored], "only a tab opened from a page follows its opener")
    }

    func testAForegroundTabStillGoesAfterTheActiveOne() {
        let s = makeStore()
        let new = s.store.openTab(url: url("n"), in: s.space)
        XCTAssertEqual(today(s.store, s.space), [s.a, new, s.b, s.c])
    }
}
