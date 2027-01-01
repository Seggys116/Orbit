import Foundation

public extension BrowserStore {

    func pinnedNodes(in spaceID: SpaceID) -> [SidebarNode] {
        space(spaceID)?.pinned ?? []
    }

    func node(_ id: UUID, in spaceID: SpaceID) -> SidebarNode? {
        PinnedNodeTree.find(id, in: pinnedNodes(in: spaceID))
    }

    func folder(_ id: FolderID, in spaceID: SpaceID) -> Folder? {
        PinnedNodeTree.findFolder(id, in: pinnedNodes(in: spaceID))
    }

    func path(to nodeID: UUID, in spaceID: SpaceID) -> [Int]? {
        PinnedNodeTree.path(to: nodeID, in: pinnedNodes(in: spaceID))
    }

    func node(at path: [Int], in spaceID: SpaceID) -> SidebarNode? {
        PinnedNodeTree.node(at: path, in: pinnedNodes(in: spaceID))
    }

    // MARK: - Create

    @discardableResult
    func createFolder(name: String, in spaceID: SpaceID, parent parentFolderID: FolderID? = nil, at index: Int = .max) -> FolderID {
        let folder = Folder(name: name)
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.inserting(.folder(folder), parentFolderID: parentFolderID, at: index, into: space.pinned)
        }
        return folder.id
    }

    @discardableResult
    func createFolder(fromSelection tabIDs: [TabID], name: String, in spaceID: SpaceID, parent parentFolderID: FolderID? = nil) -> FolderID {
        var folder = Folder(name: name)
        var next = state
        var seen = Set<TabID>()
        let ordered = tabIDs.reversed().filter { seen.insert($0).inserted }.reversed()
        let selected = Dictionary(grouping: ordered.compactMap { next.tabs[$0] }, by: \.spaceID)
        var pinned = Set<TabID>()
        for index in next.spaces.indices {
            let space = next.spaces[index]
            let tabs = selected[space.id] ?? []
            let newlyPinned = tabs.filter { $0.section != .pinned && !space.isTemporary }
            let ids = Set(newlyPinned.map(\.id))
            if !ids.isEmpty {
                Self.removeMembership(ids, from: &next.spaces[index])
                next.spaces[index].isPinnedSectionCollapsed = false
                for tab in newlyPinned {
                    detachFromSplit(tab.id, in: &next)
                    next.tabs[tab.id]?.section = .pinned
                    next.tabs[tab.id]?.archivedAt = nil
                    next.tabs[tab.id]?.isUnloaded = false
                    next.tabs[tab.id]?.pinnedURL = tab.url
                    next.tabs[tab.id]?.pinnedTitle = tab.title.isEmpty ? nil : tab.title
                    next.tabs[tab.id]?.tidyGroup = nil
                    pinned.insert(tab.id)
                }
            }
            if space.id == spaceID {
                let existing = Set(space.pinned.flatMap(\.allTabIDs)).intersection(seen)
                next.spaces[index].pinned = PinnedNodeTree.removingTabs(existing, from: next.spaces[index].pinned)
                folder.children = ordered.compactMap { existing.contains($0) || ids.contains($0) ? .tab($0) : nil }
                next.spaces[index].pinned = PinnedNodeTree.inserting(
                    .folder(folder), parentFolderID: parentFolderID, at: .max, into: next.spaces[index].pinned
                )
            } else {
                next.spaces[index].pinned.append(contentsOf: newlyPinned.map { .tab($0.id) })
            }
        }
        let restored = pinned.contains { state.tabs[$0]?.section == .archived }
        mutateState(archiveChanged: restored, spacesChanged: true) { $0 = next }
        for id in tabIDs where pinned.remove(id) != nil {
            NotificationCenter.default.post(name: .orbitTabDidPin, object: nil, userInfo: ["tabID": id])
        }
        return folder.id
    }

    // MARK: - Rename / icon

    func renameFolder(_ id: FolderID, to name: String, in spaceID: SpaceID) {
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.updatingFolder(id, in: space.pinned) { $0.name = name }
        }
    }

    func setFolderIcon(_ icon: String?, isEmoji: Bool, forFolder id: FolderID, in spaceID: SpaceID) {
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.updatingFolder(id, in: space.pinned) {
                $0.icon = icon
                $0.iconIsEmoji = isEmoji
            }
        }
    }

    // MARK: - Expand / collapse

    func setFolderExpanded(_ id: FolderID, expanded: Bool, in spaceID: SpaceID) {
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.updatingFolder(id, in: space.pinned) { $0.isExpanded = expanded }
        }
    }

    func toggleFolderExpanded(_ id: FolderID, in spaceID: SpaceID) {
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.updatingFolder(id, in: space.pinned) { $0.isExpanded.toggle() }
        }
    }

    // MARK: - Delete (always hoists children)

    func deleteFolder(_ id: FolderID, in spaceID: SpaceID) {
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.hoistingChildren(ofFolder: id, in: space.pinned)
        }
    }

    // MARK: - Move (drag-and-drop reparenting / reordering)

    func moveNode(_ nodeID: UUID, toParent parentFolderID: FolderID?, atIndex index: Int, in spaceID: SpaceID) {
        mutateSpace(spaceID) { space in
            space.pinned = PinnedNodeTree.moveNode(nodeID, toParent: parentFolderID, atIndex: index, in: space.pinned)
        }
    }
}
