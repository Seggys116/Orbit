import XCTest

@MainActor
final class PinnedNodeSortTests: XCTestCase {

    private let spaceID = UUID()

    private func tab(_ title: String, _ url: String = "https://example.com", accessed: TimeInterval = 0, created: TimeInterval = 0) -> Tab {
        Tab(
            spaceID: spaceID, section: .pinned, url: URL(string: url)!, title: title,
            lastAccessedAt: Date(timeIntervalSince1970: accessed), createdAt: Date(timeIntervalSince1970: created)
        )
    }

    private func table(_ tabs: [Tab]) -> [TabID: Tab] {
        Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
    }

    private func allIDs(_ nodes: [SidebarNode]) -> [UUID] {
        nodes.flatMap { node -> [UUID] in
            guard case .folder(let folder) = node else { return [node.id] }
            return [folder.id] + allIDs(folder.children)
        }
    }

    func test_name_putsFoldersFirstAndSortsEveryLevel() throws {
        let banana = tab("banana"), apple = tab("Apple"), ten = tab("Page 10"), two = tab("Page 2")
        let inner = Folder(name: "Alpha", children: [.tab(ten.id), .tab(two.id)])
        let zoo = Folder(name: "Zoo", children: [.tab(banana.id), .folder(inner)])
        let art = Folder(name: "art")
        let nodes: [SidebarNode] = [.tab(apple.id), .folder(zoo), .folder(art)]

        let sorted = PinnedNodeSort.sorted(nodes, by: .name, tabs: table([banana, apple, ten, two]))

        XCTAssertEqual(sorted.map(\.id), [art.id, zoo.id, apple.id])
        XCTAssertEqual(PinnedNodeTree.findFolder(zoo.id, in: sorted)?.children.map(\.id), [inner.id, banana.id])
        XCTAssertEqual(PinnedNodeTree.findFolder(inner.id, in: sorted)?.children.map(\.id), [two.id, ten.id], "numbers sort by value")
    }

    func test_foldersSortByName_whateverTheOrder() {
        let old = tab("Old", accessed: 1, created: 1), new = tab("New", accessed: 2, created: 2)
        let b = Folder(name: "B", children: [.tab(new.id)]), a = Folder(name: "A", children: [.tab(old.id)])
        for order in PinnedSortOrder.allCases {
            let sorted = PinnedNodeSort.sorted([.folder(b), .folder(a)], by: order, tabs: table([old, new]))
            XCTAssertEqual(sorted.map(\.id), [a.id, b.id], "\(order)")
        }
    }

    func test_website_ignoresWWWAndBreaksTiesByName() {
        let zed = tab("Zed", "https://www.apple.com/z"), ant = tab("Ant", "https://apple.com/a"), git = tab("Aaa", "https://github.com")
        let sorted = PinnedNodeSort.sorted([.tab(git.id), .tab(zed.id), .tab(ant.id)], by: .website, tabs: table([zed, ant, git]))
        XCTAssertEqual(sorted.map(\.id), [ant.id, zed.id, git.id])
    }

    func test_website_usesTheSiteTheTabIsPinnedTo() {
        var wandered = tab("Wandered", "https://zzz.com")
        wandered.pinnedURL = URL(string: "https://aaa.com")!
        let other = tab("Other", "https://mmm.com")
        let sorted = PinnedNodeSort.sorted([.tab(other.id), .tab(wandered.id)], by: .website, tabs: table([wandered, other]))
        XCTAssertEqual(sorted.map(\.id), [wandered.id, other.id])
    }

    func test_dates_putTheLatestFirst() {
        let a = tab("A", accessed: 30, created: 1), b = tab("B", accessed: 10, created: 3), c = tab("C", accessed: 20, created: 2)
        let nodes: [SidebarNode] = [.tab(b.id), .tab(c.id), .tab(a.id)]
        let tabs = table([a, b, c])
        XCTAssertEqual(PinnedNodeSort.sorted(nodes, by: .recentlyUsed, tabs: tabs).map(\.id), [a.id, c.id, b.id])
        XCTAssertEqual(PinnedNodeSort.sorted(nodes, by: .newestFirst, tabs: tabs).map(\.id), [b.id, c.id, a.id])
    }

    func test_ties_keepTheirOrder() {
        let tabs = (0..<40).map { _ in tab("Same") }
        let folders = (0..<10).map { _ in Folder(name: "Same") }
        let nodes = folders.map(SidebarNode.folder) + tabs.map { SidebarNode.tab($0.id) }
        for order in PinnedSortOrder.allCases {
            XCTAssertEqual(PinnedNodeSort.sorted(nodes, by: order, tabs: table(tabs)).map(\.id), nodes.map(\.id), "\(order)")
        }
    }

    func test_missingTabs_goLastInTheirOrder() {
        let known = tab("Known"), ghost1 = UUID(), ghost2 = UUID()
        let sorted = PinnedNodeSort.sorted([.tab(ghost1), .tab(known.id), .tab(ghost2)], by: .name, tabs: table([known]))
        XCTAssertEqual(sorted.map(\.id), [known.id, ghost1, ghost2])
    }

    func test_noIDIsLostOrDuplicated_andSortingTwiceChangesNothing() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<50 {
            var tabs: [Tab] = []
            func forest(depth: Int) -> [SidebarNode] {
                (0..<Int.random(in: 0...5, using: &generator)).map { _ in
                    if depth < 3, Bool.random(using: &generator) {
                        return .folder(Folder(name: ["a", "B", "c"].randomElement(using: &generator)!, children: forest(depth: depth + 1)))
                    }
                    let made = tab(["x", "Y", "z"].randomElement(using: &generator)!, accessed: .random(in: 0...3), created: .random(in: 0...3))
                    if Int.random(in: 0..<5, using: &generator) > 0 { tabs.append(made) }
                    return .tab(made.id)
                }
            }
            let nodes = forest(depth: 0)
            for order in PinnedSortOrder.allCases {
                let sorted = PinnedNodeSort.sorted(nodes, by: order, tabs: table(tabs))
                XCTAssertEqual(allIDs(sorted).sorted { $0.uuidString < $1.uuidString }, allIDs(nodes).sorted { $0.uuidString < $1.uuidString })
                for id in allIDs(nodes) {
                    XCTAssertEqual(PinnedNodeTree.parentFolderID(of: id, in: sorted), PinnedNodeTree.parentFolderID(of: id, in: nodes))
                }
                XCTAssertEqual(PinnedNodeSort.sorted(sorted, by: order, tabs: table(tabs)), sorted)
            }
        }
    }

    func test_keepingExpansion_takesOpenStateFromCurrentOnly() {
        let leaf = UUID()
        let id = UUID()
        let before: [SidebarNode] = [.tab(leaf), .folder(Folder(id: id, name: "F", isExpanded: true))]
        let current: [SidebarNode] = [.folder(Folder(id: id, name: "F", isExpanded: false)), .tab(leaf)]
        let restored = PinnedNodeSort.keepingExpansion(of: current, in: before)
        XCTAssertEqual(restored.map(\.id), [leaf, id])
        XCTAssertEqual(PinnedNodeTree.findFolder(id, in: restored)?.isExpanded, false)
    }
}
