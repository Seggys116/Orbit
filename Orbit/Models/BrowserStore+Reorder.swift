import Foundation

nonisolated public enum SidebarSide: Sendable, Hashable {
    case before
    case after
}

nonisolated public enum SidebarPlacement {

    public static func placing(_ block: [UUID], _ side: SidebarSide, of anchor: UUID, in ids: [UUID]) -> [UUID] {
        let members = Set(block)
        guard !members.contains(anchor) else { return ids }
        var result = ids.filter { !members.contains($0) }
        guard let index = result.firstIndex(of: anchor) else { return ids }
        result.insert(contentsOf: block, at: side == .before ? index : index + 1)
        return result
    }
}

// Every position here is named by the neighbour it sits beside, never by index: the lists a person sees leave out entries the model holds.
public extension BrowserStore {

    /// The tab's split panes, or the tab alone; panes move together because the sidebar draws them as one cell.
    func splitMembers(of id: UUID) -> [UUID] {
        guard let groupID = state.tabs[id]?.splitGroupID, let group = state.splitGroups[groupID], group.tabIDs.contains(id) else { return [id] }
        return group.tabIDs
    }

    // MARK: - Pinned

    func placePinned(
        _ nodeID: UUID, _ side: SidebarSide, of anchorID: UUID, in spaceID: SpaceID,
        capturedURL: URL? = nil, capturedTitle: String? = nil
    ) {
        let nodes = pinnedNodes(in: spaceID)
        let anchorSiblings = PinnedNodeTree.siblings(of: anchorID, in: nodes).map(\.id)
        let anchor = outermost(side, of: anchorID, in: anchorSiblings)

        if PinnedNodeTree.find(nodeID, in: nodes) != nil {
            let siblings = Set(PinnedNodeTree.siblings(of: nodeID, in: nodes).map(\.id))
            let block = splitMembers(of: nodeID).filter { siblings.contains($0) }
            guard !block.contains(anchor), PinnedNodeTree.placement(of: nodeID, side, beside: anchor, in: nodes) != nil else { return }
            mutateSpace(spaceID) { space in
                var neighbour = anchor
                var edge = side
                for member in block {
                    guard let place = PinnedNodeTree.placement(of: member, edge, beside: neighbour, in: space.pinned) else { return }
                    space.pinned = PinnedNodeTree.moveNode(member, toParent: place.parentFolderID, atIndex: place.index, in: space.pinned)
                    neighbour = member
                    edge = .after
                }
            }
        } else if state.tabs[nodeID] != nil, let place = PinnedNodeTree.placement(of: nodeID, side, beside: anchor, in: nodes) {
            pin(nodeID, toParent: place.parentFolderID, atIndex: place.index, in: spaceID, capturedURL: capturedURL, capturedTitle: capturedTitle)
        }
    }

    func placePinned(
        _ nodeID: UUID, inFolder folderID: FolderID?, in spaceID: SpaceID,
        capturedURL: URL? = nil, capturedTitle: String? = nil
    ) {
        let nodes = pinnedNodes(in: spaceID)
        if let folderID, PinnedNodeTree.findFolder(folderID, in: nodes) == nil { return }
        if PinnedNodeTree.find(nodeID, in: nodes) != nil {
            let siblings = Set(PinnedNodeTree.siblings(of: nodeID, in: nodes).map(\.id))
            let block = splitMembers(of: nodeID).filter { siblings.contains($0) }
            mutateSpace(spaceID) { space in
                for member in block {
                    space.pinned = PinnedNodeTree.moveNode(member, toParent: folderID, atIndex: .max, in: space.pinned)
                }
            }
        } else if state.tabs[nodeID] != nil {
            pin(nodeID, toParent: folderID, atIndex: .max, in: spaceID, capturedURL: capturedURL, capturedTitle: capturedTitle)
        }
    }

    func sortPinned(by order: PinnedSortOrder, in spaceID: SpaceID) {
        guard let index = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        var newState = state
        newState.spaces[index].pinned = PinnedNodeSort.sorted(newState.spaces[index].pinned, by: order, tabs: newState.tabs)
        newState.gatherAllSplitMembers()
        state = newState
    }

    // MARK: - Today

    func placeInToday(_ id: TabID, _ side: SidebarSide, of anchorID: TabID?, in spaceID: SpaceID) {
        guard let tab = state.tabs[id], tab.section != .archived, id != anchorID, let destination = space(spaceID) else { return }
        if let anchorID, !destination.today.contains(anchorID) { return }
        if tab.spaceID != spaceID {
            moveTab(id, toSpace: spaceID, section: .today)
        } else if tab.section == .pinned {
            unpin(id)
        }
        guard let index = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        let today = state.spaces[index].today
        let block = splitMembers(of: id).filter { today.contains($0) }
        guard !block.isEmpty else { return }
        let reordered: [TabID]
        if let anchorID {
            reordered = SidebarPlacement.placing(block, side, of: outermost(side, of: anchorID, in: today), in: today)
        } else {
            reordered = today.filter { !block.contains($0) } + block
        }
        guard reordered != today else { return }
        state.spaces[index].today = reordered
    }

    // MARK: - Favourites

    func placeFavorite(_ id: UUID, _ side: SidebarSide, of anchorID: UUID, in spaceID: SpaceID) {
        let ids = favorites(for: spaceID).map(\.id)
        guard ids.contains(id) else { return }
        let reordered = SidebarPlacement.placing([id], side, of: anchorID, in: ids)
        if reordered != ids { reorderFavorites(reordered, in: spaceID) }
    }

    // MARK: - Helpers

    private func outermost(_ side: SidebarSide, of anchorID: UUID, in ids: [UUID]) -> UUID {
        let members = Set(splitMembers(of: anchorID))
        let present = ids.filter { members.contains($0) }
        return (side == .before ? present.first : present.last) ?? anchorID
    }
}
