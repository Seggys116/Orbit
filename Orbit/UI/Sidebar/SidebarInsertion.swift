import SwiftUI

@MainActor
enum SidebarInsertion {
    // OrbitMotion.reorder, not .interactive: interactiveSpring is tuned for tracking a pointer that is still moving, and a drop is a settle. It left rows lagging behind the release.
    static func applyToday(_ payload: SidebarDragPayload, _ insertion: DropInsertion, in spaceID: SpaceID, env: AppEnvironment) {
        withOrbitAnimation(OrbitMotion.reorder) {
            // A .favorite payload's nodeID is a Favorite.id, never a TabID; resolvedTab(forFavorite:in:) resolves it.
            let resolvedNodeID: TabID
            var needsUnpin = false
            switch payload.kind {
            case .pinnedNode:
                resolvedNodeID = payload.nodeID
                needsUnpin = true
            case .favorite:
                guard let tabID = env.resolvedTab(forFavorite: payload.nodeID, in: spaceID) else { return }
                resolvedNodeID = tabID
                needsUnpin = env.tab(tabID)?.section == .pinned
            case .todayTab:
                resolvedNodeID = payload.nodeID
            }

            // a tab in a split carries the whole split, so the row moves as one instead of leaving its other panes behind
            let block = payload.kind == .favorite ? [resolvedNodeID] : env.splitBlock(of: resolvedNodeID)

            @MainActor func apply(toIndex index: Int) {
                if needsUnpin {
                    env.unpinTab(resolvedNodeID, toIndex: index, in: spaceID)
                } else {
                    env.moveTodayTab(resolvedNodeID, toIndex: index, in: spaceID)
                }
            }

            let ids = env.todayTabs(in: spaceID).map(\.id)
            let draggedIndex = needsUnpin ? nil : ids.firstIndex(of: resolvedNodeID)

            switch insertion {
            case .before(let targetID):
                env.placeTodayBlock(block, beside: targetID, after: false, unpinning: needsUnpin, in: spaceID)
            case .after(let targetID), .insideFolder(let targetID):
                env.placeTodayBlock(block, beside: targetID, after: true, unpinning: needsUnpin, in: spaceID)
            case .groupingWithSibling(let targetID, let droppedEdge):
                guard let anchorIndex = ids.firstIndex(of: targetID) else { return }
                if env.splitGroup(for: targetID)?.tabIDs.contains(resolvedNodeID) == true { return }
                // Position first, split second: groupedSidebarRows only collapses adjacent same-group tabs into one joined row, so panes left apart in the list would render as two ordinary rows sharing a pane.
                let index = SidebarReorderMath.insertionIndex(after: anchorIndex, draggedIndex: draggedIndex)
                apply(toIndex: index)

                let edge: SplitEdge
                if let droppedEdge {
                    edge = droppedEdge
                } else if let existing = env.splitGroup(for: targetID) {
                    edge = existing.axis == .vertical ? .bottom : .right
                } else {
                    edge = env.preferredSplitEdge()
                }
                env.createSplit(existingTabID: targetID, newTabID: resolvedNodeID, edge: edge)
            }
        }
    }

    static func applyPinned(_ payload: SidebarDragPayload, _ insertion: DropInsertion, in spaceID: SpaceID, env: AppEnvironment) {
        withOrbitAnimation(OrbitMotion.reorder) {
            let resolvedNodeID: UUID
            var needsPin = false
            switch payload.kind {
            case .todayTab:
                resolvedNodeID = payload.nodeID
                needsPin = true
            case .favorite:
                guard let tabID = env.resolvedTab(forFavorite: payload.nodeID, in: spaceID) else { return }
                resolvedNodeID = tabID
                needsPin = true
            case .pinnedNode:
                resolvedNodeID = payload.nodeID
                // moveNode is scoped to this spaceID's own tree; a payload.spaceID from a different Space silently no-ops unless routed through pinTab instead.
                needsPin = payload.spaceID != spaceID
            }

            let block = payload.kind == .favorite ? [resolvedNodeID] : env.splitBlock(of: resolvedNodeID)

            switch insertion {
            case .before(let targetID):
                env.placePinnedBlock(block, at: .before(targetID), pinning: needsPin, in: spaceID)
            case .after(let targetID):
                env.placePinnedBlock(block, at: .after(targetID), pinning: needsPin, in: spaceID)
            case .insideFolder(let folderID):
                env.placePinnedBlock(block, at: .insideFolder(folderID), pinning: needsPin, in: spaceID)
            case .groupingWithSibling(let targetID, _):
                // groupIntoNewFolder's moveNode no-ops on a node not yet in the tree, so an unpinned node must be pinned first.
                if needsPin {
                    env.pinTab(resolvedNodeID, toParent: nil, atIndex: .max, in: spaceID)
                }
                groupIntoNewFolder(dragging: resolvedNodeID, onto: targetID, in: spaceID, env: env)
            }
        }
    }

    private static func groupIntoNewFolder(dragging draggedID: UUID, onto targetID: UUID, in spaceID: SpaceID, env: AppEnvironment) {
        let nodes = env.pinnedNodes(in: spaceID)
        guard draggedID != targetID else { return }
        guard !PinnedNodeTree.isDescendant(targetID, ofOrEqualTo: draggedID, in: nodes) else { return }
        guard let location = PinnedTreeLocation.locate(targetID, in: nodes) else { return }

        env.groupIntoNewFolder(
            name: "New Folder",
            firstID: targetID,
            secondID: draggedID,
            parent: location.parent,
            atIndex: location.index,
            in: spaceID
        )
    }
}
