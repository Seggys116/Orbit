import SwiftUI

struct TopTabGroups: Equatable {
    let favorites: [Favorite]
    let pinned: [SidebarNode]
    let pinnedRows: [SidebarSplitRowGroup<SidebarNode>]
    let today: [TodayListItem]
    let current: Tab?
    let orderedIDs: [TabID]
    let showsGitHub: Bool
    let allowsBookmarks: Bool

    var total: Int { orderedIDs.count }
    var currentID: TabID? { current?.id }

    @MainActor
    init(env: AppEnvironment, space: Space) {
        let enabled = !space.isTemporary && !env.isIncognito(space) && !env.isTornOffWindow
        allowsBookmarks = enabled
        favorites = enabled ? env.favorites(for: space.id) : []
        pinned = enabled ? env.pinnedNodes(in: space.id) : []
        pinnedRows = groupedSidebarRows(pinned, tab: env.tab, splitGroup: env.splitGroup(for:))
        let listed = NewTabPageModel.listed(env.todayTabs(in: space.id))
        today = tidyGroupedTodayItems(listed, splitGroup: env.splitGroup(for:))
        current = env.activeTab.flatMap { $0.spaceID == space.id ? $0 : nil }
        let ids = favorites.compactMap(\.liveTabID) + pinned.flatMap(\.allTabIDs) + listed.map(\.id)
        var seen = Set<TabID>()
        orderedIDs = ids.filter { seen.insert($0).inserted }
        showsGitHub = enabled && GitHubLiveFolderVisibility.shouldRender(config: space.githubLiveFolder, store: .shared)
    }
}

@MainActor
struct TopTabActions {
    let env: AppEnvironment

    func activate(_ id: TabID) {
        guard env.tab(id) != nil else { return }
        env.closeTopTabs()
        env.activateTabDismissingCommandBar(id)
    }

    func activate(_ favorite: Favorite, in spaceID: SpaceID) {
        if let id = favorite.liveTabID, env.tab(id) != nil {
            activate(id)
        } else {
            env.closeTopTabs()
            env.activateFavorite(favorite, in: spaceID)
        }
    }

    func warm(_ id: TabID) { env.warmTab(id) }

    @discardableResult
    func close(_ id: TabID) -> Bool {
        guard let tab = env.tab(id), env.keepingTopTabKeyboard({ SidebarMiddleClick.close(id, in: env) }) else { return false }
        if let space = env.space(tab.spaceID) {
            let remaining = TopTabGroups(env: env, space: space).total
            Self.announce("Closed \(tab.displayTitle). \(remaining) \(remaining == 1 ? "tab" : "tabs") left.")
        }
        return true
    }

    @discardableResult
    func middleClick(_ id: TabID) -> Bool { close(id) }

    func mute(_ id: TabID) {
        guard let tab = env.tab(id) else { return }
        env.muteTab(id, muted: !tab.isMuted)
    }

    func entries(for tab: Tab, onRename: (() -> Void)? = nil) -> [OrbitContextMenuEntry] {
        let entries = TabContextMenu(env: env, tab: tab, onRename: onRename).entries.map { entry -> OrbitContextMenuEntry in
            guard case .item(var item) = entry, item.title == "Close Tab" || item.title == "Close Tab (Keep Bookmark)" else {
                return entry
            }
            item.action = { close(tab.id) }
            return .item(item)
        }
        guard let space = env.space(tab.spaceID), !env.isIncognito(space), !env.isTornOffWindow else {
            return entries.removingItems(titled: ["Pin Tab", "Unpin Tab", "Add to Favorites", "Move Tab to Space", "Move to Space"])
        }
        return entries
    }

    static func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .medium) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: priority.rawValue
        ])
    }
}
