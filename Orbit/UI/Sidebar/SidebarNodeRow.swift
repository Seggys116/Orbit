import SwiftUI

struct PinnedRowValues: Equatable {
    private(set) var rows: [TabID: TabRowValue] = [:]
    private(set) var activeTabID: TabID?

    init(for node: SidebarNode, in env: AppEnvironment) {
        for tabID in node.allTabIDs {
            guard let tab = env.tab(tabID) else { continue }
            let value = TabRowValue(tab, in: env)
            rows[tabID] = value
            if value.status.isActive { activeTabID = tabID }
        }
    }

    private init(rows: [TabID: TabRowValue], activeTabID: TabID?) {
        self.rows = rows
        self.activeTabID = activeTabID
    }

    func restricted(to node: SidebarNode) -> PinnedRowValues {
        var kept: [TabID: TabRowValue] = [:]
        for tabID in node.allTabIDs { kept[tabID] = rows[tabID] }
        return PinnedRowValues(rows: kept, activeTabID: activeTabID.flatMap { kept[$0] == nil ? nil : $0 })
    }
}

struct SidebarNodeRow: View, Equatable {
    var node: SidebarNode
    var spaceID: SpaceID
    var theme: SpaceTheme
    var values: PinnedRowValues
    var depth: Int
    var onInsertion: (SidebarDragPayload, DropInsertion) -> Void

    static func == (lhs: SidebarNodeRow, rhs: SidebarNodeRow) -> Bool {
        lhs.node == rhs.node
            && lhs.spaceID == rhs.spaceID
            && lhs.theme == rhs.theme
            && lhs.values == rhs.values
            && lhs.depth == rhs.depth
    }

    private static let childTransition: AnyTransition = .asymmetric(
        insertion: .opacity.combined(with: .offset(y: -6)),
        removal: .opacity
    )

    var body: some View {
        switch node {
        case .tab(let tabID):
            if let value = values.rows[tabID] {
                SidebarDropTarget(
                    payload: SidebarDragPayload(nodeID: tabID, kind: .pinnedNode, spaceID: spaceID),
                    rowID: tabID,
                    isFolder: false,
                    accentColor: theme.readableForeground,
                    dragLabel: value.tab.displayTitle,
                    onDrop: onInsertion
                ) {
                    TabRowView(tab: value.tab, depth: depth, theme: theme, status: value.status)
                        .equatable()
                }
            }
        case .folder(let folder):
            VStack(spacing: OrbitMetrics.sidebarRowSpacing) {
                SidebarDropTarget(
                    payload: SidebarDragPayload(nodeID: folder.id, kind: .pinnedNode, spaceID: spaceID),
                    rowID: folder.id,
                    isFolder: true,
                    accentColor: theme.readableForeground,
                    onDrop: onInsertion
                ) {
                    PinnedFolderRowView(folder: folder, spaceID: spaceID, theme: theme, depth: depth)
                        .equatable()
                }

                // The children fade and settle a few points down into place while the rows below them move out of the way, driven by the withAnimation in toggleFolderExpanded. Without a transition the rows simply appear and disappear.
                if folder.isExpanded {
                    ForEach(folder.children) { child in
                        SidebarNodeRow(
                            node: child,
                            spaceID: spaceID,
                            theme: theme,
                            values: values.restricted(to: child),
                            depth: depth + 1,
                            onInsertion: onInsertion
                        )
                        .equatable()
                        .transition(Self.childTransition)
                    }
                } else if let peeked = PinnedNodeTree.peekedTabID(inCollapsedFolder: folder, activeTabID: values.activeTabID),
                          let value = values.rows[peeked] {
                    TabRowView(tab: value.tab, depth: depth + 1, theme: theme, status: value.status)
                        .equatable()
                        .transition(Self.childTransition)
                }
            }
        }
    }
}
