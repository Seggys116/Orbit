import XCTest

@MainActor
final class SidebarReorderStoreTests: XCTestCase {

    private var scratchDirectory: URL!
    private var store: BrowserStore!
    private var spaceID: SpaceID!

    override func setUp() {
        super.setUp()
        scratchDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitTests-SidebarReorder-\(UUID().uuidString)", isDirectory: true)
        store = BrowserStore(stateStore: StateStore(rootDirectory: scratchDirectory), autoArchiveInterval: nil)
        spaceID = store.activeSpace!.id
    }

    override func tearDown() {
        store = nil
        if let scratchDirectory { try? FileManager.default.removeItem(at: scratchDirectory) }
        scratchDirectory = nil
        super.tearDown()
    }

    private func open(_ name: String, _ section: TabSection = .today) -> TabID {
        let end: Int? = section == .today ? store.space(spaceID)!.today.count : nil
        return store.openTab(url: URL(string: "https://\(name).example")!, in: spaceID, section: section, at: end)
    }

    private var pinned: [UUID] { store.pinnedNodes(in: spaceID).map(\.id) }
    private var today: [TabID] { store.space(spaceID)!.today }
    private func children(_ folder: FolderID) -> [UUID]? { store.folder(folder, in: spaceID)?.children.map(\.id) }

    // MARK: - Pinned

    func test_placePinned_movesDownAndUpAmongSiblings() {
        let a = open("a", .pinned), b = open("b", .pinned), c = open("c", .pinned)
        store.placePinned(a, .after, of: b, in: spaceID)
        XCTAssertEqual(pinned, [b, a, c])
        store.placePinned(c, .before, of: b, in: spaceID)
        XCTAssertEqual(pinned, [c, b, a])
        store.placePinned(c, .after, of: a, in: spaceID)
        XCTAssertEqual(pinned, [b, a, c])
    }

    func test_placePinned_crossesFolderLevels() {
        let a = open("a", .pinned), b = open("b", .pinned)
        let folder = store.createFolder(name: "F", in: spaceID)
        store.placePinned(a, inFolder: folder, in: spaceID)
        store.placePinned(b, .before, of: a, in: spaceID)
        XCTAssertEqual(children(folder), [b, a])
        store.placePinned(b, .after, of: folder, in: spaceID)
        XCTAssertEqual(pinned, [folder, b])
        XCTAssertEqual(children(folder), [a])
    }

    func test_folderNeverLandsInsideItself() {
        let leaf = open("leaf", .pinned)
        let outer = store.createFolder(name: "Outer", in: spaceID)
        let inner = store.createFolder(name: "Inner", in: spaceID, parent: outer)
        store.placePinned(leaf, inFolder: inner, in: spaceID)
        let before = store.pinnedNodes(in: spaceID)

        store.placePinned(outer, .before, of: leaf, in: spaceID)
        store.placePinned(outer, .after, of: inner, in: spaceID)
        store.placePinned(outer, .after, of: outer, in: spaceID)
        store.placePinned(outer, inFolder: inner, in: spaceID)
        store.placePinned(outer, inFolder: outer, in: spaceID)

        XCTAssertEqual(store.pinnedNodes(in: spaceID), before)
    }

    func test_placePinned_pinsATodayTabInPlaceWithItsLivePage() {
        let a = open("a", .pinned), b = open("b", .pinned), t = open("t")
        let live = URL(string: "https://t.example/live")!
        store.placePinned(t, .before, of: b, in: spaceID, capturedURL: live, capturedTitle: "Live")
        XCTAssertEqual(pinned, [a, t, b])
        XCTAssertFalse(today.contains(t))
        XCTAssertEqual(store.tab(t)?.section, .pinned)
        XCTAssertEqual(store.tab(t)?.pinnedURL, live)
        XCTAssertEqual(store.tab(t)?.pinnedTitle, "Live")
    }

    func test_placePinned_withAMissingAnchorOrFolderChangesNothing() {
        let t = open("t")
        store.placePinned(t, .before, of: UUID(), in: spaceID)
        store.placePinned(t, inFolder: UUID(), in: spaceID)
        XCTAssertEqual(store.tab(t)?.section, .today)
        XCTAssertTrue(today.contains(t))
    }

    // MARK: - Today

    func test_placeInToday_usesTheNeighbourNotAPosition() {
        let a = open("a"), hidden = open("hidden"), b = open("b"), c = open("c")
        store.placeInToday(c, .before, of: b, in: spaceID)
        XCTAssertEqual(today.filter { [a, hidden, b, c].contains($0) }, [a, hidden, c, b])
        store.placeInToday(a, .after, of: b, in: spaceID)
        XCTAssertEqual(today.filter { [a, hidden, b, c].contains($0) }, [hidden, c, b, a])
    }

    func test_placeInToday_unpinsAPinnedTabWhereItLands() {
        let a = open("a"), b = open("b"), p = open("p", .pinned)
        store.placeInToday(p, .before, of: b, in: spaceID)
        XCTAssertEqual(today.filter { [a, b, p].contains($0) }, [a, p, b])
        XCTAssertEqual(store.tab(p)?.section, .today)
        XCTAssertFalse(pinned.contains(p))
    }

    func test_placeInToday_keepsSplitPanesTogether() throws {
        let a = open("a"), left = open("left"), right = open("right"), b = open("b")
        XCTAssertNotNil(store.createSplit(with: [left, right]))
        let mine = Set([a, left, right, b])

        store.placeInToday(b, .before, of: right, in: spaceID)
        XCTAssertEqual(today.filter(mine.contains), [a, b, left, right], "a tab never lands between two panes")

        store.placeInToday(right, .before, of: a, in: spaceID)
        XCTAssertEqual(today.filter(mine.contains), [left, right, a, b], "panes move as one")
    }

    // MARK: - Favourites

    func test_placeFavorite_movesBesideItsNeighbour() throws {
        let ids = try ["one", "two", "three"].map { name in
            try XCTUnwrap(store.addFavorite(url: URL(string: "https://\(name).favorite.example")!, title: name, in: spaceID).favoriteID)
        }
        store.placeFavorite(ids[0], .after, of: ids[2], in: spaceID)
        XCTAssertEqual(store.favorites(for: spaceID).map(\.id).filter(ids.contains), [ids[1], ids[2], ids[0]])
    }

    // MARK: - Sorting

    func test_sortPinned_reordersOnceAndKeepsSplitPanesTogether() {
        let d = open("d", .pinned), a = open("a", .pinned), c = open("c", .pinned)
        let folder = store.createFolder(name: "F", in: spaceID)
        store.sortPinned(by: .name, in: spaceID)
        XCTAssertEqual(pinned, [folder, a, c, d])

        XCTAssertNotNil(store.createSplit(with: [a, d]))
        store.sortPinned(by: .name, in: spaceID)
        XCTAssertEqual(pinned, [folder, a, d, c])
    }
}
