// Grouping only happens among siblings at the same level, not into folder children (SidebarNodeRow's own recursion), so a split pair split across a folder or the Pinned/Today divide renders as two ordinary rows.

import SwiftUI

// MARK: - Grouping

enum SidebarSplitRowGroup<Element>: Identifiable {
    case single(Element)
    case split(SplitGroup, [Tab])

    var id: String {
        switch self {
        case .single(let element):
            if let tab = element as? Tab { return "single-tab-\(tab.id)" }
            if let node = element as? SidebarNode { return "single-node-\(node.id)" }
            return "single-\(String(describing: element))"
        case .split(let group, _):
            return "split-\(group.id)"
        }
    }
}

extension SidebarSplitRowGroup: Equatable where Element: Equatable {}

func groupedSidebarRows(_ tabs: [Tab], splitGroup: (TabID) -> SplitGroup?) -> [SidebarSplitRowGroup<Tab>] {
    var result: [SidebarSplitRowGroup<Tab>] = []
    var index = 0
    while index < tabs.count {
        let tab = tabs[index]
        if let group = splitGroup(tab.id), group.tabIDs.count > 1 {
            var members = [tab]
            var lookahead = index + 1
            while lookahead < tabs.count, splitGroup(tabs[lookahead].id)?.id == group.id {
                members.append(tabs[lookahead])
                lookahead += 1
            }
            if members.count > 1 {
                result.append(.split(group, members))
                index = lookahead
                continue
            }
        }
        result.append(.single(tab))
        index += 1
    }
    return result
}

func groupedSidebarRows(
    _ nodes: [SidebarNode],
    tab tabLookup: (TabID) -> Tab?,
    splitGroup: (TabID) -> SplitGroup?
) -> [SidebarSplitRowGroup<SidebarNode>] {
    var result: [SidebarSplitRowGroup<SidebarNode>] = []
    var index = 0
    while index < nodes.count {
        let node = nodes[index]
        if case .tab(let tabID) = node, let currentTab = tabLookup(tabID),
           let group = splitGroup(tabID), group.tabIDs.count > 1 {
            var members = [currentTab]
            var lookahead = index + 1
            while lookahead < nodes.count,
                  case .tab(let nextTabID) = nodes[lookahead],
                  splitGroup(nextTabID)?.id == group.id,
                  let nextTab = tabLookup(nextTabID) {
                members.append(nextTab)
                lookahead += 1
            }
            if members.count > 1 {
                result.append(.split(group, members))
                index = lookahead
                continue
            }
        }
        result.append(.single(node))
        index += 1
    }
    return result
}

// MARK: - Joined row

struct SplitRowSelection: Equatable {
    var activeTabID: TabID?

    init(among tabs: [Tab], in env: AppEnvironment) {
        let active = env.activeTabID
        activeTabID = tabs.contains { $0.id == active } ? active : nil
    }
}

struct SplitGroupRowView: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    var group: SplitGroup
    var tabs: [Tab]
    var depth: Int = 0
    var theme: SpaceTheme
    /// From the list that owns the row; a row hosted on its own reads it itself.
    var selection: SplitRowSelection?

    @State private var hoveredPaneID: TabID?

    static func == (lhs: SplitGroupRowView, rhs: SplitGroupRowView) -> Bool {
        lhs.group == rhs.group
            && lhs.depth == rhs.depth
            && lhs.theme == rhs.theme
            && lhs.selection == rhs.selection
            && lhs.tabs.elementsEqual(rhs.tabs, by: { TabRowPresentation.visibleTabMatches($0, $1) })
    }

    var body: some View {
        let activeTabID = (selection ?? SplitRowSelection(among: tabs, in: env)).activeTabID
        HStack(spacing: OrbitMetrics.sidebarSplitGroupInnerInset) {
            ForEach(tabs) { tab in
                paneSegment(tab, isActive: tab.id == activeTabID)
            }
        }
        .padding(.horizontal, OrbitMetrics.sidebarSplitGroupInnerInset)
        .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset + OrbitMetrics.sidebarSplitGroupInnerInset)
        .padding(.leading, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset + CGFloat(depth) * OrbitMetrics.sidebarIndentPerDepth)
        .padding(.trailing, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
        .frame(height: OrbitMetrics.sidebarRowHeight)
        .background(
            RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
                // The same whether or not the split is the active tab: the active pane's own pill says which one is, and a container that also lit up stacked with it.
                .fill(theme.readableForeground.opacity(OrbitMetrics.sidebarSplitRowContainerOpacity))
                .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
                .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            // The pointer can exit through a pill's own edge fast enough that the pill's own onHover(false) never fires, stranding an x visible over an unhovered row.
            if !hovering { hoveredPaneID = nil }
        }
        .orbitRightClickMenu { splitGroupMenuEntries }
    }

    private var splitGroupMenuEntries: [OrbitContextMenuEntry] {
        var entries: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: "Separate All Tabs", systemImage: "rectangle.split.2x1.slash") {
                env.separateAllTabs(group.id)
            }),
            .divider(),
        ]
        for tab in tabs {
            entries.append(.item(OrbitContextMenuItem(
                title: tab.displayTitle, systemImage: "rectangle.split.2x1",
                submenu: SplitLayoutOption.menuEntries(forPaneOf: tab, in: env)
            )))
        }
        entries.append(.divider())
        for tab in tabs {
            entries.append(.item(OrbitContextMenuItem(title: "Close \(tab.displayTitle)", systemImage: "xmark") {
                env.closeTabPreservingBookmark(tab.id)
            }))
        }
        entries.append(.item(OrbitContextMenuItem(title: "Close Split", systemImage: "xmark.square", isDestructive: true) {
            for tab in tabs { env.closeTabPreservingBookmark(tab.id) }
        }))
        return entries
    }

    private func paneSegment(_ tab: Tab, isActive: Bool) -> some View {
        let isPaneHovered = hoveredPaneID == tab.id
        return HStack(spacing: OrbitMetrics.sidebarSplitGroupContentSpacing) {
            FaviconView(url: tab.faviconURL, host: tab.url.host() ?? tab.url.absoluteString)
                .frame(width: OrbitMetrics.faviconSize, height: OrbitMetrics.faviconSize)
                .clipShape(RoundedRectangle(cornerRadius: OrbitMetrics.sidebarFaviconCornerRadius))
            Text(tab.displayTitle)
                .font(isActive ? OrbitFont.sidebarRowActive : OrbitFont.sidebarRow)
                .foregroundStyle(
                    theme.readableForeground.opacity(
                        isActive ? OrbitMetrics.sidebarRowLabelOpacityActive : OrbitMetrics.sidebarRowLabelOpacityInactive
                    )
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .orbitTooltip(tab.displayTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask(
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(
                            colors: [.black, isPaneHovered ? .clear : .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: OrbitMetrics.sidebarCloseButtonSize)
                    }
                )
        }
        .padding(.horizontal, OrbitMetrics.sidebarSplitGroupInnerInset)
        // An overlay, not a reserved-width close control or one inserted only on hover: either of those reflows the pane on hover, which can land the very click that arrives on a button that just moved.
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxHeight: .infinity)
        // After both .frames, deliberately: a catcher or overlay attached before them would anchor to the title's intrinsic width rather than the pane's own trailing edge.
        .background(paneActivationCatcher(tab))
        .overlay(alignment: .trailing) {
            paneCloseControl(tab)
                .opacity(isPaneHovered ? 1 : 0)
                .padding(.trailing, OrbitMetrics.sidebarSplitGroupInnerInset)
        }
        .background(
            RoundedRectangle(cornerRadius: OrbitMetrics.sidebarSplitGroupPaneCornerRadius)
                .fill(
                    theme.readableForeground.opacity(
                        isActive
                            ? OrbitMetrics.sidebarActiveRowOpacity
                            : (isPaneHovered ? OrbitMetrics.sidebarSplitGroupPaneHoverOpacity : OrbitMetrics.sidebarSplitGroupPaneOpacity)
                    )
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredPaneID = tab.id
            } else if hoveredPaneID == tab.id {
                hoveredPaneID = nil
            }
        }
        .onMiddleClick { SidebarMiddleClick.close(tab.id, in: env) }
        .sidebarDragSource(dragPayload(for: tab)) {
            SidebarDragLabel(title: tab.displayTitle)
        }
    }

    private func dragPayload(for tab: Tab) -> SidebarDragPayload {
        SidebarDragPayload(
            nodeID: tab.id,
            kind: tab.section == .pinned ? .pinnedNode : .todayTab,
            spaceID: tab.spaceID
        )
    }

    // AppKit catcher, not .onTapGesture: SwiftUI gestures and AppKit mouseDown are independent, so both would fire and the pane would activate as its own close ran.
    private func paneActivationCatcher(_ tab: Tab) -> some View {
        OrbitNSActionButton(
            action: { env.activateTabDismissingCommandBar(tab.id) },
            hitContains: { bounds, point in
                SidebarRowPillHitTarget.contains(
                    point,
                    in: bounds,
                    cornerRadius: OrbitMetrics.sidebarSplitGroupPaneCornerRadius
                )
            },
            // On release: a press that turns into a drag must not switch tabs first.
            firesOnRelease: true
        ) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func paneCloseControl(_ tab: Tab) -> some View {
        OrbitNSActionButton(action: { env.closeTabPreservingBookmark(tab.id) }) {
            Image(systemName: "xmark")
                .font(.system(size: OrbitMetrics.sidebarUtilityGlyphSize, weight: .bold))
                .frame(width: OrbitMetrics.sidebarCloseButtonSize, height: OrbitMetrics.sidebarCloseButtonSize)
        }
        .foregroundStyle(theme.readableSecondaryForeground)
        .orbitTooltip("Close \(tab.displayTitle)")
    }
}
