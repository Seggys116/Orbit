import Foundation
import SwiftUI

typealias SplitOrientation = SplitGroup.Axis

typealias SplitEdge = SplitDirection

extension SplitDirection {
    var label: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }

    var symbolName: String {
        switch self {
        case .left, .right: "rectangle.split.2x1"
        case .top, .bottom: "rectangle.split.1x2"
        }
    }
}

struct SplitDropZone: Equatable {
    var edge: SplitEdge
    var targetTabID: TabID
}

// Single destination partitioned by its own diagonals: separate .dropDestinations positioned with .position(x:y:) would each register over the whole card since that modifier doesn't shrink the hit area.
/// A pane arriving in a split. The layout is already in its final shape when this starts; the view moves the arriving pane in from `edge` and gives the pane beside it a squeeze, both as progress goes from 0 to 1, so the page is laid out once and only compositing moves.
struct SplitMotion: Equatable {
    var id = UUID()
    var arrivingTabID: TabID
    var edge: SplitEdge
    var progress: CGFloat
    var previousLayout: SplitLayout?
}

enum SplitDropZoneGeometry {
    static func edge(
        at location: CGPoint,
        in size: CGSize,
        allowedOrientation: SplitOrientation? = nil
    ) -> SplitEdge {
        guard size.width > 0, size.height > 0 else { return .right }

        let left = location.x / size.width
        let right = 1 - left
        let top = location.y / size.height
        let bottom = 1 - top

        let nearestHorizontal = min(left, right)
        let nearestVertical = min(top, bottom)
        if nearestHorizontal < nearestVertical || (nearestHorizontal == nearestVertical && allowedOrientation != .vertical) {
            return left <= right ? .left : .right
        }
        return top <= bottom ? .top : .bottom
    }
}

extension AppEnvironment {

    func splitGroup(for tabID: TabID) -> SplitGroup? { store.splitGroup(for: tabID) }

    // the tabs a sidebar drag of this one carries: its whole split, in the order the sidebar lists them, so the split moves as one
    // row; only members in the same list (Today, or the same Pinned folder) come along, and a tab in no split is just itself
    func splitBlock(of tabID: TabID) -> [TabID] {
        guard let tab = tab(tabID), let group = splitGroup(for: tabID), group.tabIDs.count > 1 else { return [tabID] }
        let siblings: [TabID]
        if tab.section == .pinned {
            let nodes = pinnedNodes(in: tab.spaceID)
            guard let location = PinnedTreeLocation.locate(tabID, in: nodes) else { return [tabID] }
            let list: [SidebarNode]
            if let folderID = location.parent, case .folder(let folder)? = PinnedNodeTree.find(folderID, in: nodes) {
                list = folder.children
            } else {
                list = nodes
            }
            siblings = list.compactMap { if case .tab(let id) = $0 { return id } else { return nil } }
        } else {
            siblings = todayTabs(in: tab.spaceID).map(\.id)
        }
        let block = siblings.filter { group.tabIDs.contains($0) }
        return block.contains(tabID) && block.count > 1 ? block : [tabID]
    }

    var activeSplitGroup: SplitGroup? {
        guard let activeTabID else { return nil }
        return splitGroup(for: activeTabID)
    }

    // puts a dragged block beside an anchor in Today: the first member where a single tab would go, each next one right after the one before it
    func placeTodayBlock(_ block: [TabID], beside anchorID: TabID, after: Bool, unpinning: Bool, in spaceID: SpaceID) {
        guard !block.contains(anchorID) else { return }
        var previous: TabID?
        for member in block {
            let ids = todayTabs(in: spaceID).map(\.id)
            let draggedIndex = unpinning ? nil : ids.firstIndex(of: member)
            let index: Int
            if let previous, let previousIndex = ids.firstIndex(of: previous) {
                index = SidebarReorderMath.insertionIndex(after: previousIndex, draggedIndex: draggedIndex)
            } else if let anchorIndex = ids.firstIndex(of: anchorID) {
                index = after
                    ? SidebarReorderMath.insertionIndex(after: anchorIndex, draggedIndex: draggedIndex)
                    : SidebarReorderMath.insertionIndex(before: anchorIndex, draggedIndex: draggedIndex)
            } else {
                return
            }
            if unpinning {
                unpinTab(member, toIndex: index, in: spaceID)
            } else {
                moveTodayTab(member, toIndex: index, in: spaceID)
            }
            previous = member
        }
    }

    enum PinnedBlockTarget {
        case before(UUID)
        case after(UUID)
        case insideFolder(FolderID)
    }

    // the same for the Pinned tree, where a tab that is not pinned yet is pinned on the way
    func placePinnedBlock(_ block: [UUID], at target: PinnedBlockTarget, pinning: Bool, in spaceID: SpaceID) {
        switch target {
        case .before(let id), .after(let id): guard !block.contains(id) else { return }
        case .insideFolder: break
        }
        var previous: UUID?
        for member in block {
            let nodes = pinnedNodes(in: spaceID)
            let memberLocation = pinning ? nil : PinnedTreeLocation.locate(member, in: nodes)
            func sameParent(_ anchor: (parent: FolderID?, index: Int)) -> Int? {
                guard let memberLocation, memberLocation.parent == anchor.parent else { return nil }
                return memberLocation.index
            }
            let parent: FolderID?
            let index: Int
            if let previous, let after = PinnedTreeLocation.locate(previous, in: nodes) {
                parent = after.parent
                index = SidebarReorderMath.insertionIndex(after: after.index, draggedIndex: sameParent(after))
            } else {
                switch target {
                case .before(let id):
                    let anchor = PinnedTreeLocation.locate(id, in: nodes) ?? (parent: nil, index: nodes.count)
                    parent = anchor.parent
                    index = SidebarReorderMath.insertionIndex(before: anchor.index, draggedIndex: sameParent(anchor))
                case .after(let id):
                    let anchor = PinnedTreeLocation.locate(id, in: nodes) ?? (parent: nil, index: nodes.count)
                    parent = anchor.parent
                    index = SidebarReorderMath.insertionIndex(after: anchor.index, draggedIndex: sameParent(anchor))
                case .insideFolder(let folderID):
                    parent = folderID
                    index = .max
                }
            }
            if pinning {
                pinTab(member, toParent: parent, atIndex: index, in: spaceID)
            } else {
                moveNode(member, toParent: parent, atIndex: index, in: spaceID)
            }
            previous = member
        }
    }

    func splitPanes(containing tabID: TabID) -> [Tab] { store.splitPanes(containing: tabID) }

    func preferredSplitOrientation() -> SplitOrientation {
        AppEnvironment.preferredSplitOrientation(in: contentAreaSize)
    }

    static func preferredSplitOrientation(in size: CGSize) -> SplitOrientation {
        guard size.width > 0, size.height > 0 else { return .horizontal }
        let sideBySideShorterSide = min(size.width / 2, size.height)
        let stackedShorterSide = min(size.width, size.height / 2)
        return sideBySideShorterSide >= stackedShorterSide ? .horizontal : .vertical
    }

    func preferredSplitEdge() -> SplitEdge {
        preferredSplitOrientation() == .horizontal ? .right : .bottom
    }

    @discardableResult
    func createSplit(existingTabID: TabID, newTabID: TabID, edge: SplitEdge) -> UUID? {
        guard store.tab(existingTabID) != nil, store.tab(newTabID) != nil else { return nil }

        if let existingGroup = store.splitGroup(for: existingTabID) {
            return addToSplit(tabID: newTabID, groupID: existingGroup.id, edge: edge, beside: existingTabID)
        }

        let orderedIDs = edge.insertsBefore ? [newTabID, existingTabID] : [existingTabID, newTabID]
        beginSplitMotion(arriving: newTabID, edge: edge)
        guard let groupID = store.createSplit(with: orderedIDs, axis: edge.orientation) else {
            splitMotion = nil
            return nil
        }
        materializeWebContents(for: newTabID, url: store.tab(newTabID)?.url ?? URL(string: "orbit://new-tab")!, isWake: true)
        activateTab(existingTabID)
        return groupID
    }

    /// Starts a pane's arrival at progress 0 in the same turn as the layout change, so the first frame already shows it at its start, and eases progress to 1 on the next turn. The motion is cleared once it has landed, so a settled split carries no transform.
    func beginSplitMotion(arriving tabID: TabID, edge: SplitEdge, previousLayout: SplitLayout? = nil) {
        let motion = SplitMotion(arrivingTabID: tabID, edge: edge, progress: 0, previousLayout: previousLayout)
        splitMotion = motion
        DispatchQueue.main.async { [weak self] in
            guard let self, self.splitMotion?.id == motion.id else { return }
            withAnimation(OrbitMotion.standard) { self.splitMotion?.progress = 1 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.splitMotion?.id == motion.id else { return }
            self.splitMotion = nil
        }
    }

    @discardableResult
    func addToSplit(tabID: TabID, groupID: UUID, edge requestedEdge: SplitEdge, beside anchorTabID: TabID? = nil) -> UUID? {
        guard let group = state.splitGroups[groupID] else { return nil }
        let flat = group.layout?.isFlat == true
        let focused = !flat && anchorTabID == nil && activeSplitGroup?.id == groupID ? activeTabID : nil
        let target = anchorTabID ?? focused ?? (requestedEdge.insertsBefore ? group.tabIDs.first : group.tabIDs.last)
        let edge = focused.flatMap { group.stackAxis(for: $0) }.map { axis -> SplitEdge in
            if axis == .vertical { return requestedEdge.insertsBefore ? .top : .bottom }
            return requestedEdge.insertsBefore ? .left : .right
        } ?? requestedEdge
        beginSplitMotion(arriving: tabID, edge: edge, previousLayout: group.layout)
        let extendsFlatStack = anchorTabID == nil && flat && edge.orientation == group.axis
        guard store.addToSplit(tabID, groupID: groupID, at: edge.insertsBefore ? 0 : nil,
                               beside: extendsFlatStack ? nil : target, axis: edge.orientation, before: edge.insertsBefore) else {
            splitMotion = nil
            return nil
        }
        materializeWebContents(for: tabID, url: store.tab(tabID)?.url ?? URL(string: "orbit://new-tab")!, isWake: true)
        // The pane that just arrived takes focus, as the active tab, when the split is the one on screen.
        if activeSplitGroup?.id == groupID, let index = state.splitGroups[groupID]?.tabIDs.firstIndex(of: tabID) {
            focusedSplitPaneIndex = index
        }
        markVisibleTabsViewed()
        return groupID
    }

    @discardableResult
    func movePane(_ tabID: TabID, by offset: Int) -> Bool {
        // The focused pane is the one holding the active tab, so it follows the move by itself.
        store.movePaneInSplit(tabID, by: offset)
    }

    /// Where a pane lands when it is dropped on `edge` of another pane of its split: just before or after that pane, in the order of the split.
    static func rearrangedIndex(from source: Int, onto target: Int, edge: SplitEdge) -> Int {
        var destination = edge.insertsBefore ? target : target + 1
        if source < destination { destination -= 1 }
        return destination
    }

    /// Moves a pane to the side of another pane of the same split. The active tab does not change, so the focus follows the page.
    @discardableResult
    func rearrangePane(_ tabID: TabID, onto targetTabID: TabID, edge: SplitEdge) -> Bool {
        guard let group = splitGroup(for: tabID) else { return false }
        return store.updateSplit(group.id) {
            $0.rearrange(tabID, beside: targetTabID, axis: edge.orientation, before: edge.insertsBefore)
        }
    }

    @discardableResult
    func movePane(_ tabID: TabID, toward edge: SplitEdge) -> Bool {
        guard let group = splitGroup(for: tabID) else { return false }
        return store.updateSplit(group.id) { $0.move(tabID, toward: edge) }
    }

    func focusSplitPane(toward edge: SplitEdge) {
        guard let group = activeSplitGroup, let activeTabID,
              let neighbor = group.layout?.neighbor(of: activeTabID, toward: edge),
              let index = group.tabIDs.firstIndex(of: neighbor) else { return }
        focusSplitPane(index: index)
    }

    /// Takes the pane out of its split and leaves its page open. The pane's close control is `closeSplitPaneTab`.
    func closeSplitPane(_ tabID: TabID) {
        store.removeFromSplit(tabID)
    }

    /// What the close control on a pane does: closes that one page, by the same rule as Close Tab, and leaves
    /// the other panes as they were. A split of three keeps its other two; a split of two leaves the survivor
    /// full size. Focus lands on the pane beside the closed one, not on whichever tab the Space last used.
    func closeSplitPaneTab(_ tabID: TabID) {
        let survivor = splitGroup(for: tabID).flatMap { group -> TabID? in
            let stacked = group.stackAxis(for: tabID) == .vertical
            return group.layout?.neighbor(of: tabID, toward: stacked ? .bottom : .right)
                ?? group.layout?.neighbor(of: tabID, toward: stacked ? .top : .left)
        }
        let wasActive = activeTabID == tabID

        if let page = tab(tabID), NewTabPageModel.isUnlisted(page) {
            discardNewTabPage(tabID)
        } else {
            closeTabPreservingBookmark(tabID)
        }

        guard wasActive, let survivor, tab(survivor) != nil else { return }
        activateTab(survivor)
    }

    func separateAllTabs(_ groupID: UUID) {
        store.dissolveSplit(groupID)
    }

    @discardableResult
    func setSplitAxis(_ axis: SplitOrientation, forGroup groupID: UUID) -> Bool {
        store.setSplitAxis(axis, forGroup: groupID)
    }

    func resizeSplit(_ groupID: UUID, fractions: [Double]) {
        store.setSplitFractions(fractions, forGroup: groupID, minimumFraction: OrbitMetrics.splitMinimumFraction)
    }

    func focusSplitPane(index: Int) {
        guard let group = activeSplitGroup, index >= 0, index < group.tabIDs.count else { return }
        let tabID = group.tabIDs[index]
        activateTab(tabID)
        // activateTab does not move AppKit's first responder by itself.
        webContents[tabID]?.focus()
    }

    func focusAdjacentSplitPane(offset: Int) {
        guard let group = activeSplitGroup, !group.tabIDs.isEmpty else { return }
        let count = group.tabIDs.count
        let newIndex = ((focusedSplitPaneIndex + offset) % count + count) % count
        focusSplitPane(index: newIndex)
    }
}
