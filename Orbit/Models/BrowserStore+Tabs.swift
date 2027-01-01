import Foundation

extension Notification.Name {
    static let orbitTabDidPin = Notification.Name("OrbitTabDidPin")
    static let orbitRecentlyClosedDidChange = Notification.Name("OrbitRecentlyClosedDidChange")
}

struct ClosedTabRecord: Sendable, Hashable {
    var tabID: TabID
    var previousSection: TabSection
    var closedAt: Date
    var pinnedURL: URL?
    var pinnedTitle: String?
}

public extension BrowserStore {

    // MARK: - Queries

    func tab(_ id: TabID) -> Tab? { state.tabs[id] }

    func todayTabs(in spaceID: SpaceID) -> [Tab] {
        guard let space = space(spaceID) else { return [] }
        return space.today.compactMap { state.tabs[$0] }
    }

    func activeTab(in spaceID: SpaceID) -> Tab? {
        guard let id = state.activeTabBySpace[spaceID] else { return nil }
        guard let tab = state.tabs[id], tab.spaceID == spaceID else { return nil }
        return tab
    }

    var activeTab: Tab? {
        guard let spaceID = state.activeSpaceID, let id = state.activeTabBySpace[spaceID] else { return nil }
        return state.tabs[id]
    }

    func archivedTabs(in spaceID: SpaceID? = nil) -> [Tab] {
        access(keyPath: \.state)
        if let cached = archivedTabsCache[spaceID] {
            // a replacement can also be a web view updating one live title. validate only on the next archive read.
            guard archiveChecks.remove(spaceID) != nil else { return cached }
            let tabs = state.tabs
            var count = 0
            for tab in tabs.values where tab.section == .archived && (spaceID == nil || tab.spaceID == spaceID) {
                count += 1
            }
            if cached.count == count, cached.allSatisfy({ tabs[$0.id] == $0 }) { return cached }
        }
        let result = state.tabs.values
            .filter { $0.section == .archived && (spaceID == nil || $0.spaceID == spaceID) }
            .sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
        archivedTabsCache[spaceID] = result
        return result
    }

    // MARK: - Opening

    @discardableResult
    func openTab(url: URL, in spaceID: SpaceID, section requestedSection: TabSection = .today, at index: Int? = nil, activate: Bool = true, openedFrom openerID: TabID? = nil) -> TabID {
        let section: TabSection = state.spaces.first { $0.id == spaceID }?.isTemporary == true ? .today : requestedSection
        let tab = Tab(spaceID: spaceID, section: section, url: url, pinnedURL: section == .pinned ? url : nil)
        mutateState(archiveChanged: section == .archived, spacesChanged: true) { newState in
            newState.tabs[tab.id] = tab

            if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == spaceID }) {
                switch section {
                case .today:
                    var today = newState.spaces[spaceIndex].today
                    // After the active tab, or after the last pane of its split: a tab slotted between two panes tears the split's one sidebar row in two.
                    let afterActive: Int? = activate ? newState.activeTabBySpace[spaceID].flatMap { activeID in
                        let members = newState.tabs[activeID]?.splitGroupID.flatMap { newState.splitGroups[$0]?.tabIDs } ?? [activeID]
                        return members.compactMap { today.firstIndex(of: $0) }.max().map { $0 + 1 }
                    } : nil
                    let afterOpener: Int? = openerID.flatMap { insertionIndexAfter(opener: $0, in: spaceID, today: today, state: newState) }
                    let clamped = (index ?? afterOpener ?? afterActive).map { max(0, min($0, today.count)) } ?? today.count
                    today.insert(tab.id, at: clamped)
                    newState.spaces[spaceIndex].today = today
                case .pinned:
                    let insertIndex = index ?? newState.spaces[spaceIndex].pinned.count
                    newState.spaces[spaceIndex].pinned = PinnedNodeTree.inserting(
                        .tab(tab.id), parentFolderID: nil, at: insertIndex, into: newState.spaces[spaceIndex].pinned
                    )
                case .favorite, .archived:
                    break
                }
            }

            if activate {
                newState.activeTabBySpace[spaceID] = tab.id
                newState.activeSpaceID = spaceID
            } else if let openerID, section == .today {
                lastBackgroundTabOpenedFrom[openerID] = tab.id
            }

        }
        return tab.id
    }

    /// where a tab opened from a page goes: after the tab it came from, or after the last one already opened from it, so a run of middle-clicks keeps its order; the top of Today when the opener is pinned
    private func insertionIndexAfter(opener openerID: TabID, in spaceID: SpaceID, today: [TabID], state: OrbitState) -> Int? {
        func endOfGroup(_ tabID: TabID) -> Int? {
            let members = state.tabs[tabID]?.splitGroupID.flatMap { state.splitGroups[$0]?.tabIDs } ?? [tabID]
            return members.compactMap { today.firstIndex(of: $0) }.max().map { $0 + 1 }
        }
        if let previous = lastBackgroundTabOpenedFrom[openerID], state.tabs[previous]?.spaceID == spaceID, let index = endOfGroup(previous) {
            return index
        }
        if let index = endOfGroup(openerID) { return index }
        return state.tabs[openerID]?.spaceID == spaceID ? 0 : nil
    }

    func selectTab(_ id: TabID) {
        selectTab(id, updatingActiveTab: true, updatingActiveSpace: true)
    }

    internal func selectTab(_ id: TabID, updatingActiveTab: Bool, updatingActiveSpace: Bool) {
        // Without this the pane shows an archived page the sidebar has no row for — and that pairing persists across a relaunch.
        if state.tabs[id]?.section == .archived { restoreFromArchive(id, to: .today) }
        guard var tab = state.tabs[id] else { return }
        tab.lastAccessedAt = Date()
        mutateState { state in
            state.tabs[id] = tab
            if updatingActiveTab { state.activeTabBySpace[tab.spaceID] = id }
            if updatingActiveSpace { state.activeSpaceID = tab.spaceID }
        }
    }

    /// Selecting a tab was the only thing that ever moved `lastAccessedAt`, so a tab navigated in all day still read as idle to the archive sweep the moment it stopped being active.
    func noteTabAccessed(_ id: TabID, at date: Date = Date()) {
        guard let tab = state.tabs[id],
              date.timeIntervalSince(tab.lastAccessedAt) >= Self.tabAccessedStampInterval
        else { return }
        mutateState(archiveChanged: tab.section == .archived) { $0.tabs[id]?.lastAccessedAt = date }
    }

    /// Every navigation commit used to stamp the tab, and each stamp is a whole-state write that reschedules
    /// autosave and a CloudKit reconcile. A 30 s stamp is a sixtieth of the 30 minute renderer-release threshold, and the
    /// archive sweep's shortest interval is 12 hours.
    static let tabAccessedStampInterval: TimeInterval = 30

    // MARK: - Closing

    func closeTab(_ id: TabID) {
        guard let tab = state.tabs[id] else { return }
        switch tab.section {
        case .today, .favorite:
            archiveTab(id)
            pushRecentlyClosed(ClosedTabRecord(tabID: id, previousSection: .today, closedAt: Date()))
        case .pinned:
            // The unpin leaves the closed tab in the Space, so without this it also stays active — and its caller has already released the renderer, which is a blank pane.
            let previousState = state
            let wasActive = state.activeTabBySpace[tab.spaceID] == id
            unpin(id)
            if wasActive,
               let successor = fallbackActiveTab(excluding: id, in: tab.spaceID, previousState: previousState, newState: state) {
                mutateState { $0.activeTabBySpace[tab.spaceID] = successor }
            }
            pushRecentlyClosed(
                ClosedTabRecord(
                    tabID: id,
                    previousSection: .pinned,
                    closedAt: Date(),
                    pinnedURL: tab.pinnedURL,
                    pinnedTitle: tab.pinnedTitle
                )
            )
        case .archived:
            break
        }
    }

    func discardTab(_ id: TabID) {
        guard let tab = state.tabs[id] else { return }
        var newState = state
        removeFromAllContainers(id, spaceID: tab.spaceID, in: &newState)
        newState.tabs.removeValue(forKey: id)
        if newState.activeTabBySpace[tab.spaceID] == id {
            newState.activeTabBySpace[tab.spaceID] = fallbackActiveTab(excluding: id, in: tab.spaceID, previousState: state, newState: newState)
        }
        mutateState(archiveChanged: tab.section == .archived, spacesChanged: true) { $0 = newState }
    }

    // MARK: - Bookmarked (pinned) rows that are also open tabs

    // No fallbackActiveTab: this is a deactivation, not "give me the next tab".
    // A successor here materialises folder siblings, which was the reported bug.
    func closeTabKeepingPin(_ id: TabID) {
        guard let tab = state.tabs[id], tab.section == .pinned else { return }
        mutateState { newState in
            newState.tabs[id]?.isUnloaded = true
            if let origin = tab.pinnedURL, tab.hasNavigatedAwayFromPinnedURL {
                newState.tabs[id]?.url = origin
                newState.tabs[id]?.title = tab.pinnedTitle ?? ""
            }
            if newState.activeTabBySpace[tab.spaceID] == id {
                newState.activeTabBySpace[tab.spaceID] = nil
            }
        }
    }

    func removeBookmark(_ id: TabID) {
        guard let tab = state.tabs[id], tab.section == .pinned else { return }
        pushRecentlyClosed(
            ClosedTabRecord(
                tabID: id,
                previousSection: .pinned,
                closedAt: Date(),
                pinnedURL: tab.pinnedURL,
                pinnedTitle: tab.pinnedTitle
            )
        )
        archiveTab(id)
    }

    func closeTabsInSpace(_ spaceID: SpaceID, section: TabSection = .today) {
        let ids: [TabID]
        switch section {
        case .today: ids = space(spaceID)?.today ?? []
        case .pinned: ids = pinnedNodes(in: spaceID).flatMap(\.allTabIDs)
        case .favorite: ids = favorites(for: spaceID).compactMap(\.liveTabID)
        case .archived:
            clearArchive(in: spaceID)
            return
        }
        var seen = Set<TabID>()
        let tabs = ids.compactMap { state.tabs[$0] }.filter { $0.section != .archived && seen.insert($0.id).inserted }
        guard !tabs.isEmpty else { return }
        var next = state
        var histories = activationHistoryBySpace
        let bySpace = Dictionary(grouping: tabs, by: \.spaceID)
        for index in next.spaces.indices {
            let space = next.spaces[index]
            guard let closing = bySpace[space.id] else { continue }
            let removed = Set(closing.map(\.id))
            let pinned = space.pinned.flatMap(\.allTabIDs)
            var open = Set(space.today).union(pinned)
            var today = space.today
            var history = histories[space.id] ?? []
            var first = 0
            let todayPositions = Dictionary(space.today.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
            let pinnedPositions = Dictionary(pinned.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
            var active = next.activeTabBySpace[space.id]
            for tab in closing {
                let id = tab.id
                if tab.section == .pinned {
                    today.append(id)
                } else {
                    open.remove(id)
                }
                guard active == id else { continue }
                let order = tab.section == .pinned ? pinned : today
                let position = tab.section == .pinned ? pinnedPositions[id] : todayPositions[id]
                var successor = history.last { $0 != id && open.contains($0) }
                if successor == nil, let position {
                    if position + 1 < order.count, open.contains(order[position + 1]) {
                        successor = order[position + 1]
                    } else if position > 0, open.contains(order[position - 1]), !removed.contains(order[position - 1]) {
                        successor = order[position - 1]
                    }
                }
                while first < today.count && !open.contains(today[first]) { first += 1 }
                if successor == nil {
                    successor = today.dropFirst(first).first { $0 != id && open.contains($0) }
                        ?? pinned.first { $0 != id && open.contains($0) }
                }
                if successor == nil && tab.section == .pinned { continue }
                history.removeAll { $0 == id }
                history.append(id)
                if history.count > activationHistoryCapacity { history.removeFirst() }
                active = successor
            }
            next.activeTabBySpace[space.id] = active
            histories[space.id] = history
            Self.removeMembership(removed, from: &next.spaces[index])
            next.spaces[index].today.append(contentsOf: closing.filter { $0.section == .pinned }.map(\.id))
        }
        var closed = recentlyClosedRecords
        for var tab in tabs {
            detachFromSplit(tab.id, in: &next)
            tab.splitGroupID = nil
            tab.splitIndex = 0
            if tab.section == .pinned {
                closed.append(ClosedTabRecord(tabID: tab.id, previousSection: .pinned, closedAt: Date(),
                                              pinnedURL: tab.pinnedURL, pinnedTitle: tab.pinnedTitle))
                tab.section = .today
                tab.tidiedTitle = nil
                tab.tidyGroup = nil
            } else {
                tab.section = .archived
                tab.archivedAt = Date()
                tab.isUnloaded = true
                tab.archivedFolderTrail = nil
                closed.append(ClosedTabRecord(tabID: tab.id, previousSection: .today, closedAt: Date()))
            }
            next.tabs[tab.id] = tab
        }
        mutateState(archiveChanged: tabs.contains { $0.section != .pinned }, spacesChanged: true) { $0 = next }
        activationHistoryBySpace = histories
        recentlyClosedRecords = Array(closed.suffix(recentlyClosedCapacity))
    }

    internal static func removeMembership(_ ids: Set<TabID>, from space: inout Space) {
        space.today.removeAll { ids.contains($0) }
        space.pinned = PinnedNodeTree.removingTabs(ids, from: space.pinned)
        for index in space.favorites.indices {
            if let live = space.favorites[index].liveTabID, ids.contains(live) {
                space.favorites[index].liveTabID = nil
            }
        }
    }

    private func pushRecentlyClosed(_ record: ClosedTabRecord) {
        recentlyClosedRecords.append(record)
        if recentlyClosedRecords.count > recentlyClosedCapacity {
            recentlyClosedRecords.removeFirst(recentlyClosedRecords.count - recentlyClosedCapacity)
        }
    }

    func reopenLastClosedTab() {
        guard let record = recentlyClosedRecords.popLast(), state.tabs[record.tabID] != nil else { return }
        restoreClosedTab(record)
        selectTab(record.tabID)
    }

    /// chrome.sessions.restore(sessionId) needs one specific entry back, not just the newest.
    /// Selection is the caller's, so a window-scoped AppEnvironment can do it through its own scoping.
    @discardableResult
    func reopenClosedTab(_ tabID: TabID) -> Bool {
        guard let index = recentlyClosedRecords.lastIndex(where: { $0.tabID == tabID }) else { return false }
        let record = recentlyClosedRecords.remove(at: index)
        guard state.tabs[record.tabID] != nil else { return false }
        restoreClosedTab(record)
        return true
    }

    private func restoreClosedTab(_ record: ClosedTabRecord) {
        switch record.previousSection {
        case .pinned:
            pin(record.tabID)
            var newState = state
            newState.tabs[record.tabID]?.pinnedURL = record.pinnedURL
            newState.tabs[record.tabID]?.pinnedTitle = record.pinnedTitle
            state = newState
        case .today, .favorite, .archived:
            restoreFromArchive(record.tabID, to: .today)
        }
    }

    // MARK: - Pin / unpin

    func pin(_ id: TabID, capturedURL: URL? = nil, capturedTitle: String? = nil) {
        guard let tab = state.tabs[id], tab.section != .pinned else { return }
        guard let spaceIndex = state.spaces.firstIndex(where: { $0.id == tab.spaceID }), !state.spaces[spaceIndex].isTemporary else { return }
        var newState = state
        removeFromAllContainers(id, spaceID: tab.spaceID, in: &newState)
        newState.tabs[id]?.section = .pinned
        newState.tabs[id]?.archivedAt = nil
        newState.tabs[id]?.isUnloaded = false
        newState.tabs[id]?.pinnedURL = capturedURL ?? tab.url
        let capturedOrStoredTitle = capturedTitle ?? tab.title
        newState.tabs[id]?.pinnedTitle = capturedOrStoredTitle.isEmpty ? nil : capturedOrStoredTitle
        newState.spaces[spaceIndex].pinned.append(.tab(id))
        if newState.spaces[spaceIndex].isPinnedSectionCollapsed {
            newState.spaces[spaceIndex].isPinnedSectionCollapsed = false
        }
        mutateState(archiveChanged: tab.section == .archived, spacesChanged: true) { $0 = newState }

        NotificationCenter.default.post(name: .orbitTabDidPin, object: nil, userInfo: ["tabID": id])
    }

    func pin(_ id: TabID, toParent parentFolderID: FolderID?, atIndex index: Int, in spaceID: SpaceID, capturedURL: URL? = nil, capturedTitle: String? = nil) {
        guard let tab = state.tabs[id] else { return }
        guard let destinationSpaceIndex = state.spaces.firstIndex(where: { $0.id == spaceID }), !state.spaces[destinationSpaceIndex].isTemporary else { return }
        let wasAlreadyPinned = tab.section == .pinned
        let sourceSpaceID = tab.spaceID
        var newState = state
        removeFromAllContainers(id, spaceID: sourceSpaceID, in: &newState)
        newState.tabs[id]?.spaceID = spaceID
        newState.tabs[id]?.section = .pinned
        newState.tabs[id]?.archivedAt = nil
        newState.tabs[id]?.isUnloaded = false
        if !wasAlreadyPinned {
            newState.tabs[id]?.pinnedURL = capturedURL ?? tab.url
            let capturedOrStoredTitle = capturedTitle ?? tab.title
            newState.tabs[id]?.pinnedTitle = capturedOrStoredTitle.isEmpty ? nil : capturedOrStoredTitle
        }
        newState.spaces[destinationSpaceIndex].pinned = PinnedNodeTree.inserting(
            .tab(id), parentFolderID: parentFolderID, at: index, into: newState.spaces[destinationSpaceIndex].pinned
        )
        if newState.spaces[destinationSpaceIndex].isPinnedSectionCollapsed {
            newState.spaces[destinationSpaceIndex].isPinnedSectionCollapsed = false
        }
        if sourceSpaceID != spaceID, newState.activeTabBySpace[sourceSpaceID] == id {
            newState.activeTabBySpace[sourceSpaceID] = fallbackActiveTab(excluding: id, in: sourceSpaceID, previousState: state, newState: newState)
        }
        mutateState(archiveChanged: tab.section == .archived, spacesChanged: true) { $0 = newState }

        NotificationCenter.default.post(name: .orbitTabDidPin, object: nil, userInfo: ["tabID": id])
    }

    func unpin(_ id: TabID) {
        guard let tab = state.tabs[id], tab.section == .pinned else { return }
        var newState = state
        removeFromAllContainers(id, spaceID: tab.spaceID, in: &newState)
        newState.tabs[id]?.section = .today
        newState.tabs[id]?.tidiedTitle = nil
        if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == tab.spaceID }) {
            newState.spaces[spaceIndex].today.append(id)
        }
        mutateState(spacesChanged: true) { $0 = newState }
    }

    func unpin(_ id: TabID, toIndex index: Int, in spaceID: SpaceID) {
        guard let tab = state.tabs[id], tab.section == .pinned else { return }
        var newState = state
        removeFromAllContainers(id, spaceID: tab.spaceID, in: &newState)
        newState.tabs[id]?.section = .today
        newState.tabs[id]?.tidiedTitle = nil
        if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == tab.spaceID }) {
            var today = newState.spaces[spaceIndex].today
            let clamped = max(0, min(index, today.count))
            today.insert(id, at: clamped)
            newState.spaces[spaceIndex].today = today
        }
        mutateState(spacesChanged: true) { $0 = newState }
    }

    func togglePin(_ id: TabID) {
        guard let tab = state.tabs[id] else { return }
        tab.section == .pinned ? unpin(id) : pin(id)
    }

    // MARK: - Pinned origin ("Resetting" a Pinned Tab)

    @discardableResult
    func resetPinnedTab(_ id: TabID) -> URL? {
        guard let tab = state.tabs[id], tab.section == .pinned else { return nil }
        guard let origin = tab.pinnedURL, tab.hasNavigatedAwayFromPinnedURL else { return nil }
        let priorURL = tab.url
        mutateState { newState in
            newState.tabs[id]?.url = origin
            newState.tabs[id]?.title = tab.pinnedTitle ?? ""
        }
        return priorURL
    }

    func replacePinnedURLWithCurrent(_ id: TabID) {
        guard let tab = state.tabs[id], tab.section == .pinned else { return }
        mutateState { newState in
            newState.tabs[id]?.pinnedURL = tab.url
            newState.tabs[id]?.pinnedTitle = tab.title.isEmpty ? nil : tab.title
        }
    }

    func setPinnedURL(_ id: TabID, to url: URL) {
        guard let tab = state.tabs[id], tab.section == .pinned else { return }
        mutateState { newState in
            newState.tabs[id]?.pinnedURL = url
            newState.tabs[id]?.pinnedTitle = nil
        }
    }

    // MARK: - Archive

    func archiveTab(_ id: TabID) {
        guard var tab = state.tabs[id], tab.section != .archived else { return }
        var newState = state
        let folderTrail = tab.section == .pinned
            ? PinnedNodeTree.folderTrail(to: id, in: pinnedNodes(in: tab.spaceID))
            : []
        removeFromAllContainers(id, spaceID: tab.spaceID, in: &newState)
        tab.section = .archived
        tab.archivedAt = Date()
        tab.isUnloaded = true
        // the copy predates the split cleanup above
        tab.splitGroupID = nil
        tab.splitIndex = 0
        tab.archivedFolderTrail = folderTrail.isEmpty ? nil : folderTrail
        newState.tabs[id] = tab

        if newState.activeTabBySpace[tab.spaceID] == id {
            newState.activeTabBySpace[tab.spaceID] = fallbackActiveTab(excluding: id, in: tab.spaceID, previousState: state, newState: newState)
        }
        mutateState(archiveChanged: true, spacesChanged: true) { $0 = newState }
    }

    func restoreFromArchive(_ id: TabID, to section: TabSection = .today) {
        guard var tab = state.tabs[id], tab.section == .archived else { return }
        var newState = state
        let trail = tab.archivedFolderTrail ?? []
        tab.section = section
        tab.archivedAt = nil
        tab.isUnloaded = false
        tab.archivedFolderTrail = nil
        newState.tabs[id] = tab
        if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == tab.spaceID }) {
            switch section {
            case .pinned where !trail.isEmpty:
                newState.spaces[spaceIndex].pinned = PinnedNodeTree.restoring(
                    .tab(id), intoTrail: trail, into: newState.spaces[spaceIndex].pinned
                )
            case .pinned:
                newState.spaces[spaceIndex].pinned.append(.tab(id))
            default:
                newState.spaces[spaceIndex].today.append(id)
            }
        }
        mutateState(archiveChanged: true, spacesChanged: true) { $0 = newState }
    }

    func clearArchive(in spaceID: SpaceID? = nil) {
        var newState = state
        let idsToRemove = Set(
            newState.tabs.values
                .filter { $0.section == .archived && (spaceID == nil || $0.spaceID == spaceID) }
                .map(\.id)
        )
        guard !idsToRemove.isEmpty else { return }
        for id in idsToRemove {
            newState.tabs.removeValue(forKey: id)
        }
        recentlyClosedRecords.removeAll { idsToRemove.contains($0.tabID) }
        mutateState(archiveChanged: true) { $0 = newState }
    }

    // MARK: - Reordering / moving

    func reorderTab(_ id: TabID, toIndex index: Int, in spaceID: SpaceID) {
        guard let spaceIndex = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        var newState = state
        var today = newState.spaces[spaceIndex].today
        guard let currentIndex = today.firstIndex(of: id) else { return }
        today.remove(at: currentIndex)
        let clamped = max(0, min(index, today.count))
        today.insert(id, at: clamped)
        newState.spaces[spaceIndex].today = today
        state = newState
    }

    func moveTab(_ id: TabID, toSpace destinationSpaceID: SpaceID, section: TabSection? = nil) {
        guard var tab = state.tabs[id], state.spaces.contains(where: { $0.id == destinationSpaceID }) else { return }
        var newState = state
        let sourceSpaceID = tab.spaceID
        let destinationIsTemporary = state.spaces.first { $0.id == destinationSpaceID }?.isTemporary == true
        let resolvedSection: TabSection = destinationIsTemporary ? .today : (section ?? (tab.section == .pinned ? .pinned : .today))
        removeFromAllContainers(id, spaceID: tab.spaceID, in: &newState)
        tab.spaceID = destinationSpaceID
        tab.section = resolvedSection
        newState.tabs[id] = tab
        if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == destinationSpaceID }) {
            switch resolvedSection {
            case .pinned: newState.spaces[spaceIndex].pinned.append(.tab(id))
            default: newState.spaces[spaceIndex].today.append(id)
            }
        }
        if newState.activeTabBySpace[sourceSpaceID] == id {
            newState.activeTabBySpace[sourceSpaceID] = fallbackActiveTab(excluding: id, in: sourceSpaceID, previousState: state, newState: newState)
        }
        mutateState(archiveChanged: state.tabs[id]?.section == .archived || resolvedSection == .archived, spacesChanged: true) { $0 = newState }
    }

    // MARK: - Renaming

    func renameTab(_ id: TabID, to customTitle: String) {
        guard state.tabs[id] != nil else { return }
        mutateState(archiveChanged: state.tabs[id]?.section == .archived) { $0.tabs[id]?.customTitle = customTitle }
    }

    func resetTabName(_ id: TabID) {
        guard state.tabs[id] != nil else { return }
        mutateState(archiveChanged: state.tabs[id]?.section == .archived) { $0.tabs[id]?.customTitle = nil }
    }

    func setTidiedTitle(_ tidied: String?, forTab id: TabID) {
        guard let existing = state.tabs[id], existing.tidiedTitle != tidied else { return }
        mutateState(archiveChanged: state.tabs[id]?.section == .archived) { $0.tabs[id]?.tidiedTitle = tidied }
    }

    func clearAllTidiedTitles() {
        var newState = state
        var changed = false
        for id in newState.tabs.keys where newState.tabs[id]?.tidiedTitle != nil {
            newState.tabs[id]?.tidiedTitle = nil
            changed = true
        }
        guard changed else { return }
        state = newState
    }

    // MARK: - Tidy Tabs groups

    @discardableResult
    func applyTidyTabGroups(_ groups: [(name: String, tabIDs: [TabID])], in spaceID: SpaceID) -> [String] {
        guard let spaceIndex = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return [] }
        var newState = state
        let today = newState.spaces[spaceIndex].today
        let todaySet = Set(today)

        var assigned: [TabID: String] = [:]
        var order: [TabID] = []
        var appliedNames: [String] = []

        for group in groups {
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            var members: [TabID] = []
            for id in group.tabIDs {
                guard todaySet.contains(id), assigned[id] == nil else { continue }
                guard newState.tabs[id]?.section == .today, newState.tabs[id]?.spaceID == spaceID else { continue }
                assigned[id] = name
                members.append(id)
            }
            guard !members.isEmpty else { continue }
            appliedNames.append(name)
            order.append(contentsOf: members)
        }

        guard !assigned.isEmpty else { return [] }

        let ungrouped = today.filter { assigned[$0] == nil }

        for id in today {
            newState.tabs[id]?.tidyGroup = assigned[id]
        }
        newState.spaces[spaceIndex].today = ungrouped + order
        state = newState
        return appliedNames
    }

    func removeTidyGroup(named name: String, in spaceID: SpaceID) {
        guard let space = state.spaces.first(where: { $0.id == spaceID }) else { return }
        var newState = state
        var changed = false
        for id in space.today where newState.tabs[id]?.tidyGroup == name {
            newState.tabs[id]?.tidyGroup = nil
            changed = true
        }
        guard changed else { return }
        state = newState
    }

    func tidyGroupMembers(named name: String, in spaceID: SpaceID) -> [TabID] {
        guard let space = state.spaces.first(where: { $0.id == spaceID }) else { return [] }
        return space.today.filter { state.tabs[$0]?.tidyGroup == name }
    }

    // MARK: - Zoom

    // Duplicated, not read from SiteZoomStore/ZoomStep.p100: this file is also compiled into the SiteZoomStore-less OrbitTests target.
    static let unzoomedFactor: Double = 1.0

    func setZoomFactor(_ factor: Double?, for id: TabID) {
        guard state.tabs[id] != nil else { return }
        let normalized: Double? = (factor == Self.unzoomedFactor) ? nil : factor
        guard state.tabs[id]?.zoomFactor != normalized else { return }
        mutateState(archiveChanged: state.tabs[id]?.section == .archived) { $0.tabs[id]?.zoomFactor = normalized }
    }

    // MARK: - Duplication

    @discardableResult
    func duplicateTab(_ id: TabID) -> TabID? {
        guard let original = state.tabs[id] else { return nil }
        var newState = state
        var copy = Tab(spaceID: original.spaceID, section: original.section, url: original.url)
        copy.title = original.title
        copy.customTitle = original.customTitle
        copy.faviconURL = original.faviconURL
        copy.zoomFactor = original.zoomFactor
        copy.siteProfileID = original.siteProfileID
        newState.tabs[copy.id] = copy

        switch original.section {
        case .today:
            if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == original.spaceID }),
               let position = newState.spaces[spaceIndex].today.firstIndex(of: id) {
                newState.spaces[spaceIndex].today.insert(copy.id, at: position + 1)
            } else if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == original.spaceID }) {
                newState.spaces[spaceIndex].today.append(copy.id)
            }
        case .pinned:
            if let spaceIndex = newState.spaces.firstIndex(where: { $0.id == original.spaceID }) {
                let tree = newState.spaces[spaceIndex].pinned
                let parentID = PinnedNodeTree.parentFolderID(of: id, in: tree)
                let siblingPath = PinnedNodeTree.path(to: id, in: tree)
                let insertIndex = (siblingPath?.last ?? tree.count - 1) + 1
                newState.spaces[spaceIndex].pinned = PinnedNodeTree.inserting(
                    .tab(copy.id), parentFolderID: parentID, at: insertIndex, into: tree
                )
            }
        case .favorite, .archived:
            break
        }

        mutateState(archiveChanged: original.section == .archived, spacesChanged: true) { $0 = newState }
        return copy.id
    }

    // MARK: - Shared removal helper

    func removeFromAllContainers(_ id: TabID, spaceID: SpaceID, in newState: inout OrbitState) {
        guard let spaceIndex = newState.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        newState.spaces[spaceIndex].today.removeAll { $0 == id }
        newState.tabs[id]?.tidyGroup = nil
        newState.spaces[spaceIndex].pinned = PinnedNodeTree.removing(id, from: newState.spaces[spaceIndex].pinned).forest
        for favoriteIndex in newState.spaces[spaceIndex].favorites.indices
        where newState.spaces[spaceIndex].favorites[favoriteIndex].liveTabID == id {
            newState.spaces[spaceIndex].favorites[favoriteIndex].liveTabID = nil
        }
        detachFromSplit(id, in: &newState)
    }

    func detachFromSplit(_ id: TabID, in newState: inout OrbitState) {
        guard let groupID = newState.tabs[id]?.splitGroupID, var group = newState.splitGroups[groupID] else { return }
        group.tabIDs.removeAll { $0 == id }
        newState.tabs[id]?.splitGroupID = nil
        newState.tabs[id]?.splitIndex = 0

        if group.tabIDs.count <= 1 {
            if let onlyRemaining = group.tabIDs.first {
                newState.tabs[onlyRemaining]?.splitGroupID = nil
                newState.tabs[onlyRemaining]?.splitIndex = 0
            }
            newState.splitGroups.removeValue(forKey: groupID)
        } else {
            for (index, tabID) in group.tabIDs.enumerated() {
                newState.tabs[tabID]?.splitIndex = index
            }
            newState.splitGroups[groupID] = group
        }
    }

    // previousState is the pre-removal snapshot (still-unassigned `state`); newState confirms a candidate is still open.
    // Preference order: most recently active tab, then adjacent by index (the one
    // after, then the one before), then any open tab, Today before pinned.
    private func fallbackActiveTab(excluding id: TabID, in spaceID: SpaceID, previousState: OrbitState, newState: OrbitState) -> TabID? {
        guard let space = newState.spaces.first(where: { $0.id == spaceID }) else { return nil }
        let stillOpen = Set(space.today).union(space.pinned.flatMap(\.allTabIDs))

        if let history = activationHistoryBySpace[spaceID] {
            for candidate in history.reversed() where candidate != id && stillOpen.contains(candidate) {
                return candidate
            }
        }

        if let previousSpace = previousState.spaces.first(where: { $0.id == spaceID }) {
            if let adjacent = Self.adjacentStillOpenTab(to: id, in: previousSpace.today, stillOpen: stillOpen) {
                return adjacent
            }
            if let adjacent = Self.adjacentStillOpenTab(to: id, in: previousSpace.pinned.flatMap(\.allTabIDs), stillOpen: stillOpen) {
                return adjacent
            }
        }

        if let today = space.today.first(where: { $0 != id }) { return today }
        return space.pinned.flatMap(\.allTabIDs).first(where: { $0 != id })
    }

    private static func adjacentStillOpenTab(to id: TabID, in order: [TabID], stillOpen: Set<TabID>) -> TabID? {
        guard let index = order.firstIndex(of: id) else { return nil }
        if index + 1 < order.count, stillOpen.contains(order[index + 1]) { return order[index + 1] }
        if index - 1 >= 0, stillOpen.contains(order[index - 1]) { return order[index - 1] }
        return nil
    }
}
