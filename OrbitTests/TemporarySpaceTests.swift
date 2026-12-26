// the temporary Space is only tabs: they never reach disk, it has no pinned items or favourites, it cannot be deleted by hand, nothing archives it and it never syncs

import XCTest

@MainActor
final class TemporarySpaceTests: XCTestCase {

    private var scratchDirectory: URL!

    override func setUp() {
        super.setUp()
        scratchDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitTests-TemporarySpace-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let scratchDirectory { try? FileManager.default.removeItem(at: scratchDirectory) }
        scratchDirectory = nil
        super.tearDown()
    }

    private func makeStore() -> BrowserStore {
        BrowserStore(stateStore: StateStore(rootDirectory: scratchDirectory), autoArchiveInterval: nil)
    }

    private func url(_ name: String) -> URL { URL(string: "https://\(name).example.com")! }

    func testMakingTheTemporarySpaceLeavesTheOtherSpacesFavoritesAlone() throws {
        let store = makeStore()
        let home = try XCTUnwrap(store.spaces.first)
        XCTAssertFalse(home.favorites.isEmpty, "the premise is gone: the first space has no favorites")

        let id = store.ensureTemporarySpace()

        XCTAssertEqual(store.space(home.id)?.favorites, home.favorites)
        XCTAssertEqual(store.space(id)?.favorites, [])
    }

    func testEnsuringItMakesOneSpaceWithNoFavouritesAndDoesNotDoSoTwice() {
        let store = makeStore()
        let before = store.spaces.count
        let id = store.ensureTemporarySpace()
        XCTAssertEqual(store.ensureTemporarySpace(), id)
        XCTAssertEqual(store.spaces.count, before + 1)
        let temporary = try? XCTUnwrap(store.temporarySpace)
        XCTAssertEqual(temporary?.id, id)
        XCTAssertTrue(temporary?.favorites.isEmpty ?? false)
        XCTAssertEqual(temporary?.profileID, store.spaces.first { !$0.isTemporary }?.profileID, "same profile, so history and logins carry over")
        XCTAssertEqual(store.activeSpace?.isTemporary, false, "making it must not switch to it")
    }

    func testItsTabsAreNeverWrittenToDiskButTheSpaceAndEveryOtherTabAre() throws {
        let store = makeStore()
        let home = try XCTUnwrap(store.activeSpace)
        let kept = store.openTab(url: url("kept"), in: home.id)
        let temporaryID = store.ensureTemporarySpace()
        let gone = store.openTab(url: url("gone"), in: temporaryID)
        XCTAssertNotNil(store.tab(gone))

        try store.saveNow()
        let reloaded = try StateStore(rootDirectory: scratchDirectory).load()

        XCTAssertNil(reloaded.tabs[gone], "a temporary tab reached state.json")
        XCTAssertNotNil(reloaded.tabs[kept])
        let space = try XCTUnwrap(reloaded.spaces.first { $0.id == temporaryID })
        XCTAssertTrue(space.isTemporary)
        XCTAssertTrue(space.today.isEmpty)
        XCTAssertNil(reloaded.activeTabBySpace[temporaryID])
        XCTAssertNotNil(store.tab(gone), "writing to disk must not take the tab out of the running app")
    }

    func testTabsLeftBehindByACrashAreGoneAtTheNextLaunch() throws {
        let first = makeStore()
        let temporaryID = first.ensureTemporarySpace()
        let stray = first.openTab(url: url("stray"), in: temporaryID)
        var document = first.state
        document.activeSpaceID = temporaryID
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(document).write(to: scratchDirectory.appendingPathComponent("state.json"))
        XCTAssertNotNil(try StateStore(rootDirectory: scratchDirectory).load().tabs[stray], "the fixture must hold the stray tab")

        let relaunched = makeStore()

        XCTAssertNil(relaunched.tab(stray))
        XCTAssertTrue(relaunched.temporarySpace?.today.isEmpty ?? false)
        XCTAssertNotNil(relaunched.temporarySpace, "the space itself stays")
    }

    func testItCannotHoldPinnedTabsOrFavourites() throws {
        let store = makeStore()
        let home = try XCTUnwrap(store.activeSpace)
        let temporaryID = store.ensureTemporarySpace()

        let opened = store.openTab(url: url("asked-pinned"), in: temporaryID, section: .pinned)
        XCTAssertEqual(store.tab(opened)?.section, .today)
        XCTAssertTrue(store.space(temporaryID)?.pinned.isEmpty ?? false)

        store.pin(opened)
        XCTAssertEqual(store.tab(opened)?.section, .today, "pinning a temporary tab must do nothing")

        let pinnedElsewhere = store.openTab(url: url("pinned-elsewhere"), in: home.id, section: .pinned)
        store.moveTab(pinnedElsewhere, toSpace: temporaryID, section: .pinned)
        XCTAssertEqual(store.tab(pinnedElsewhere)?.section, .today, "moved in, a pinned tab becomes an ordinary one")
        XCTAssertTrue(store.space(temporaryID)?.pinned.isEmpty ?? false)

        XCTAssertFalse(store.canAddFavorite(in: temporaryID))
        store.addFavorite(url: url("fav"), title: "fav", in: home.id)
        XCTAssertTrue(store.space(temporaryID)?.favorites.isEmpty ?? false, "a favourite added elsewhere was mirrored into it")
    }

    func testItCannotBeDeletedAndDoesNotCountAsAnotherSpaceToKeep() throws {
        let store = makeStore()
        let temporaryID = store.ensureTemporarySpace()
        store.deleteSpace(temporaryID)
        XCTAssertNotNil(store.temporarySpace, "deleting it by hand must do nothing")

        let onlyRegular = try XCTUnwrap(store.spaces.first { !$0.isTemporary })
        store.deleteSpace(onlyRegular.id)
        XCTAssertNotNil(store.space(onlyRegular.id), "the last ordinary Space must stay even with a temporary one beside it")

        store.removeTemporarySpace()
        XCTAssertNil(store.temporarySpace, "switching it off removes it")
    }

    func testRemovingItTakesItsTabsAndLeavesAnotherSpaceActive() throws {
        let store = makeStore()
        let home = try XCTUnwrap(store.activeSpace)
        let temporaryID = store.ensureTemporarySpace()
        let tab = store.openTab(url: url("t"), in: temporaryID)
        store.switchToSpace(temporaryID)

        store.removeTemporarySpace()

        XCTAssertNil(store.tab(tab))
        XCTAssertEqual(store.activeSpace?.id, home.id)
    }

    func testNothingArchivesATemporaryTab() throws {
        let store = makeStore()
        let temporaryID = store.ensureTemporarySpace()
        let old = store.openTab(url: url("old"), in: temporaryID)
        let other = store.openTab(url: url("other"), in: temporaryID)
        store.state.tabs[old]?.lastAccessedAt = Date(timeIntervalSinceNow: -60 * 60 * 24 * 90)
        XCTAssertNotEqual(store.state.activeTabBySpace[temporaryID], old, "the stale tab must not be the active one, which the sweep spares")

        store.runArchiveSweep()

        XCTAssertEqual(store.tab(old)?.section, .today)
        XCTAssertNotNil(store.tab(other))
    }

    func testAWeekOfRetentionCountsFromTheLastVisitNotFromCreation() throws {
        let store = makeStore()
        let temporaryID = store.ensureTemporarySpace()
        let week: TimeInterval = 7 * 24 * 60 * 60
        let reused = store.openTab(url: url("reused"), in: temporaryID)
        let forgotten = store.openTab(url: url("forgotten"), in: temporaryID)
        let fresh = store.openTab(url: url("fresh"), in: temporaryID)
        store.state.tabs[reused]?.lastAccessedAt = Date(timeIntervalSinceNow: -week * 3)
        store.state.tabs[forgotten]?.lastAccessedAt = Date(timeIntervalSinceNow: -week * 3)
        store.selectTab(reused)
        store.selectTab(fresh)

        let swept = store.state.strippingTemporaryTabs(keepingAccessedSince: Date(timeIntervalSinceNow: -week))

        XCTAssertNotNil(swept.tabs[reused], "a tab opened again today was closed for being old")
        XCTAssertNotNil(swept.tabs[fresh])
        XCTAssertNil(swept.tabs[forgotten], "a tab nobody opened for three weeks was kept")
        XCTAssertFalse(swept.spaces.first { $0.id == temporaryID }?.today.contains(forgotten) ?? true)
    }

    func testAnOldStateFileWithoutTheFieldStillLoadsAsOrdinarySpaces() throws {
        let store = makeStore()
        try store.saveNow()
        let json = try String(contentsOf: scratchDirectory.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("\"temporary\""), "an ordinary Space must not write the new key")
        XCTAssertTrue(try StateStore(rootDirectory: scratchDirectory).load().spaces.allSatisfy { !$0.isTemporary })
    }
}
