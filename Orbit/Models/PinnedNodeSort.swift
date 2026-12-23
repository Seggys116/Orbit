import Foundation

nonisolated public enum PinnedSortOrder: String, CaseIterable, Sendable {
    case name
    case website
    case recentlyUsed
    case newestFirst

    public var title: String {
        switch self {
        case .name: return "Name"
        case .website: return "Website"
        case .recentlyUsed: return "Recently Used"
        case .newestFirst: return "Newest First"
        }
    }
}

nonisolated public enum PinnedNodeSort {

    /// Folders first by name, then tabs by `order`, at every depth. Ties and tabs missing from `tabs` keep their relative order, the missing ones last.
    public static func sorted(_ nodes: [SidebarNode], by order: PinnedSortOrder, tabs: [TabID: Tab]) -> [SidebarNode] {
        var folders: [Folder] = []
        var known: [(node: SidebarNode, tab: Tab)] = []
        var missing: [SidebarNode] = []
        for node in nodes {
            switch node {
            case .folder(var folder):
                folder.children = sorted(folder.children, by: order, tabs: tabs)
                folders.append(folder)
            case .tab(let id):
                if let tab = tabs[id] {
                    known.append((node, tab))
                } else {
                    missing.append(node)
                }
            }
        }
        let orderedFolders = stablySorted(folders) { $0.name.localizedStandardCompare($1.name) }
        let orderedTabs = stablySorted(known) { compare($0.tab, $1.tab, by: order) }
        return orderedFolders.map(SidebarNode.folder) + orderedTabs.map(\.node) + missing
    }

    /// `nodes` with every folder open or closed as it is in `current`; folders `current` does not hold keep their own state.
    public static func keepingExpansion(of current: [SidebarNode], in nodes: [SidebarNode]) -> [SidebarNode] {
        var expansion: [FolderID: Bool] = [:]
        collectExpansion(in: current, into: &expansion)
        return applying(expansion, to: nodes)
    }

    private static func collectExpansion(in nodes: [SidebarNode], into expansion: inout [FolderID: Bool]) {
        for case .folder(let folder) in nodes {
            expansion[folder.id] = folder.isExpanded
            collectExpansion(in: folder.children, into: &expansion)
        }
    }

    private static func applying(_ expansion: [FolderID: Bool], to nodes: [SidebarNode]) -> [SidebarNode] {
        nodes.map { node in
            guard case .folder(var folder) = node else { return node }
            folder.isExpanded = expansion[folder.id] ?? folder.isExpanded
            folder.children = applying(expansion, to: folder.children)
            return .folder(folder)
        }
    }

    private static func compare(_ lhs: Tab, _ rhs: Tab, by order: PinnedSortOrder) -> ComparisonResult {
        switch order {
        case .name:
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
        case .website:
            let sites = website(of: lhs).localizedStandardCompare(website(of: rhs))
            return sites == .orderedSame ? lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) : sites
        case .recentlyUsed:
            return rhs.lastAccessedAt.compare(lhs.lastAccessedAt)
        case .newestFirst:
            return rhs.createdAt.compare(lhs.createdAt)
        }
    }

    private static func website(of tab: Tab) -> String {
        let url = tab.pinnedURL ?? tab.url
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func stablySorted<Element>(_ items: [Element], by compare: (Element, Element) -> ComparisonResult) -> [Element] {
        items.enumerated().sorted { lhs, rhs in
            switch compare(lhs.element, rhs.element) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return lhs.offset < rhs.offset
            }
        }
        .map(\.element)
    }
}
