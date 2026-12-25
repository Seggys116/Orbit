import Observation
import XCTest
@testable import Orbit

@MainActor
final class UnviewedTabsTests: XCTestCase {
    private lazy var env = AppEnvironment.demo
    private var space: SpaceID!

    override func setUp() {
        super.setUp()
        let profile = Profile(name: "Personal")
        let home = Space(name: "Home", profileID: profile.id)
        env.state = OrbitState(profiles: [profile], spaces: [home], activeSpaceID: home.id)
        space = home.id
        env._test_webContentsFactory = { _, url in
            let page = MockWebContents()
            page.navigationState = NavigationState(url: url)
            return page
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: env.dataRoot.url)
        try super.tearDownWithError()
    }

    private func open(_ section: TabSection = .today, active: Bool = false) -> TabID {
        env.openTab(url: URL(string: "https://example.test/\(UUID())")!, in: space, section: section, activate: active)
    }

    func testWindowsShareMarkersButKeepIndependentSelections() {
        let foreground = open(active: true)
        let other = AppEnvironment.makeWindowScoped(sharing: env, activeSpaceID: space, isIndependentStandardWindow: true)
        other._test_webContentsFactory = env._test_webContentsFactory
        XCTAssertTrue(other.unviewedTabs === env.unviewedTabs)
        let first = open()
        XCTAssertEqual(other.unviewedTabIDs, [first])
        other.activateTab(first)
        XCTAssertEqual(other.activeTabID, first)
        XCTAssertEqual(env.activeTabID, foreground)
        XCTAssertTrue(env.unviewedTabIDs.isEmpty)

        let second = other.adoptPageCreatedTab(
            MockWebContents(), url: URL(string: "https://example.test/background")!, in: space, activate: false
        )
        XCTAssertEqual(env.unviewedTabIDs, [second])
        other.closeTab(second)
        XCTAssertTrue(env.unviewedTabIDs.isEmpty)
    }

    func testShowingASplitClearsEveryPaneAndAddingAPaneClearsJustThatTab() throws {
        _ = open(active: true)
        let left = open(), right = open(), extra = open(), hidden = open()
        let group = try XCTUnwrap(env.store.createSplit(with: [left, right]))
        XCTAssertEqual(env.unviewedTabIDs, [left, right, extra, hidden])
        env.activateTab(left)
        XCTAssertEqual(env.unviewedTabIDs, [extra, hidden])
        XCTAssertEqual(env.addToSplit(tabID: extra, groupID: group, edge: .right), group)
        XCTAssertEqual(env.unviewedTabIDs, [hidden])
    }

    func testSelectingASpaceMarksItsVisibleTabViewed() {
        let first = open(active: true)
        let other = env.store.createSpace(name: "Work", activate: false)
        let second = env.openTab(url: URL(string: "https://example.test/work")!, in: other, activate: false)
        env.store.state.activeTabBySpace[other] = second
        XCTAssertEqual(env.activeTabID, first)
        XCTAssertEqual(env.unviewedTabIDs, [second])
        env.selectSpace(other, animated: false)
        XCTAssertEqual(env.activeTabID, second)
        XCTAssertTrue(env.unviewedTabIDs.isEmpty)
    }

    func testClosedArchivedAndPinnedTabsLoseTheirMarkersEvenWhenRestored() {
        _ = open(active: true)
        let closed = open(), archived = open(), pin = open(.pinned), removed = open(.pinned)
        XCTAssertEqual(env.unviewedTabIDs, [closed, archived, pin, removed])
        env.closeTab(closed)
        XCTAssertFalse(env.unviewedTabIDs.contains(closed))
        env.reopenLastClosedTab()
        XCTAssertEqual(env.activeTabID, closed)
        env.archiveTab(archived)
        env.restoreFromArchive(archived)
        XCTAssertEqual(env.tab(archived)?.section, .today)
        env.closeTabKeepingBookmark(pin)
        XCTAssertEqual(env.tab(pin)?.section, .pinned)
        env.removeBookmark(removed)
        XCTAssertTrue(env.unviewedTabIDs.isEmpty)
    }

    func testBackupRestorePrunesDroppedTabsAndMarksTheNewSelectionViewed() throws {
        _ = open(active: true)
        let selected = open(), hidden = open()
        var backup = env.state
        backup.activeTabBySpace[space] = selected
        let url = env.dataRoot.url.appendingPathComponent("backup.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(backup).write(to: url)
        let dropped = open()
        XCTAssertEqual(env.unviewedTabIDs, [selected, hidden, dropped])
        try env.restoreData(from: StateBackup(url: url, capturedAt: Date()))
        XCTAssertNil(env.tab(dropped))
        XCTAssertEqual(env.activeTabID, selected)
        XCTAssertEqual(env.unviewedTabIDs, [hidden])
        XCTAssertTrue(UnviewedTabs(store: env.store).ids.isEmpty)
    }

    func testDocumentChangesPruneMissingAndArchivedTabsWithoutAWindowCallback() async {
        let removed = open(), archived = open(), kept = open()
        let changed = expectation(description: "unviewed tabs pruned")
        withObservationTracking { _ = env.unviewedTabIDs } onChange: { changed.fulfill() }
        env.store.discardTab(removed)
        env.store.archiveTab(archived)
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(env.unviewedTabIDs, [kept])
    }
}
