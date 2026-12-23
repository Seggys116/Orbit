import AppKit
import SwiftUI

enum SplitLayoutOption: Hashable, CaseIterable {
    case splitRight, splitLeft, splitDown, splitUp
    case movePaneBackward
    case movePaneForward
    case moveAcrossBackward, moveAcrossForward
    case addSplitTrailing
    case addSplitLeading
    case flipToHorizontal
    case flipToVertical
    case separateThisTab
    case separateAllTabs
    case expandThisPane
    case shareSplitView

    func title(inGroupWith axis: SplitGroup.Axis?) -> String {
        let isStacked = axis == .vertical
        switch self {
        case .splitRight: return "Split Right"
        case .splitLeft: return "Split Left"
        case .splitDown: return "Split Down"
        case .splitUp: return "Split Up"
        case .movePaneBackward: return isStacked ? "Move Up" : "Move Left"
        case .movePaneForward: return isStacked ? "Move Down" : "Move Right"
        case .moveAcrossBackward: return isStacked ? "Move Left" : "Move Up"
        case .moveAcrossForward: return isStacked ? "Move Right" : "Move Down"
        case .addSplitTrailing: return isStacked ? "Add Bottom Split" : "Add Right Split"
        case .addSplitLeading: return isStacked ? "Add Top Split" : "Add Left Split"
        case .flipToHorizontal: return "Convert to Horizontal Split View"
        case .flipToVertical: return "Convert to Vertical Split View"
        case .separateThisTab: return "Separate Tab from Split"
        case .separateAllTabs: return "Separate All Tabs"
        case .expandThisPane: return "Expand to Full Width"
        case .shareSplitView: return "Share Split View…"
        }
    }

    func symbolName(inGroupWith axis: SplitGroup.Axis?) -> String {
        let isStacked = axis == .vertical
        switch self {
        case .splitRight: return "rectangle.righthalf.inset.filled"
        case .splitLeft: return "rectangle.lefthalf.inset.filled"
        case .splitDown: return "rectangle.bottomhalf.inset.filled"
        case .splitUp: return "rectangle.tophalf.inset.filled"
        case .movePaneBackward: return isStacked ? "arrow.up.square" : "rectangle.lefthalf.inset.filled.arrow.left"
        case .movePaneForward: return isStacked ? "arrow.down.square" : "rectangle.righthalf.inset.filled.arrow.right"
        case .moveAcrossBackward: return isStacked ? "arrow.left.square" : "arrow.up.square"
        case .moveAcrossForward: return isStacked ? "arrow.right.square" : "arrow.down.square"
        case .addSplitTrailing: return isStacked ? "rectangle.bottomhalf.inset.filled" : "rectangle.righthalf.inset.filled"
        case .addSplitLeading: return isStacked ? "rectangle.tophalf.inset.filled" : "rectangle.lefthalf.inset.filled"
        case .flipToHorizontal: return "rectangle.split.2x1"
        case .flipToVertical: return "rectangle.split.1x2"
        case .separateThisTab: return "arrow.down.left.square"
        case .separateAllTabs: return "rectangle.split.2x1.slash"
        case .expandThisPane: return "arrow.up.left.and.arrow.down.right"
        case .shareSplitView: return "square.and.arrow.up"
        }
    }

    var flipTarget: SplitGroup.Axis? {
        switch self {
        case .flipToHorizontal: return .horizontal
        case .flipToVertical: return .vertical
        default: return nil
        }
    }

    var startsNewGroup: Bool {
        self == .splitRight || self == .addSplitTrailing || self == .separateThisTab || self == .shareSplitView
    }

    private func movement(in axis: SplitGroup.Axis?) -> SplitEdge? {
        switch self {
        case .movePaneBackward: axis == .vertical ? .top : .left
        case .movePaneForward: axis == .vertical ? .bottom : .right
        case .moveAcrossBackward: axis == .vertical ? .left : .top
        case .moveAcrossForward: axis == .vertical ? .right : .bottom
        default: nil
        }
    }

    static func options(forPaneOf tab: Tab, in env: AppEnvironment) -> [SplitLayoutOption] {
        let directions: [Self] = [.splitRight, .splitLeft, .splitDown, .splitUp]
        guard let group = env.splitGroup(for: tab.id) else { return directions }
        var options: [Self] = [.movePaneBackward, .movePaneForward, .moveAcrossBackward, .moveAcrossForward]
        if group.tabIDs.count < SplitGroup.maximumPanes {
            options += directions
            if group.layout?.isFlat == true { options += [.addSplitTrailing, .addSplitLeading] }
        }
        options.append(.separateThisTab)
        options.append(group.stackAxis(for: tab.id) == .horizontal ? .flipToVertical : .flipToHorizontal)
        options.append(contentsOf: [.separateAllTabs, .expandThisPane, .shareSplitView])
        return options
    }

    static func isEnabled(_ option: SplitLayoutOption, forPaneOf tab: Tab, in env: AppEnvironment) -> Bool {
        let group = env.splitGroup(for: tab.id)
        switch option {
        case .movePaneBackward, .movePaneForward, .moveAcrossBackward, .moveAcrossForward:
            guard let group, let edge = option.movement(in: group.stackAxis(for: tab.id)) else { return false }
            return group.layout?.neighbor(of: tab.id, toward: edge) != nil
        case .splitRight, .splitLeft, .splitDown, .splitUp, .addSplitTrailing, .addSplitLeading:
            return (group?.tabIDs.count ?? 1) < SplitGroup.maximumPanes
        case .shareSplitView:
            return !shareItems(forPaneOf: tab, in: env).isEmpty
        default:
            return true
        }
    }

    // Only http/https: an orbit:// blank pane's URL means nothing outside this process and would share a dead string.
    static func shareItems(forPaneOf tab: Tab, in env: AppEnvironment) -> [URL] {
        env.splitPanes(containing: tab.id)
            .map(\.url)
            .filter { $0.scheme == "http" || $0.scheme == "https" }
    }

    // Every branch operates on tab.id, never env.activeTabID, so picking an option from an unfocused pane's menu still acts on the pane the menu was opened from.
    static func perform(_ option: SplitLayoutOption, forPaneOf tab: Tab, in env: AppEnvironment) {
        guard isEnabled(option, forPaneOf: tab, in: env) else { return }
        switch option {
        case .splitRight: startSplit(tab: tab, edge: .right, in: env)
        case .splitLeft: startSplit(tab: tab, edge: .left, in: env)
        case .splitDown: startSplit(tab: tab, edge: .bottom, in: env)
        case .splitUp: startSplit(tab: tab, edge: .top, in: env)
        case .movePaneBackward, .movePaneForward, .moveAcrossBackward, .moveAcrossForward:
            if let edge = option.movement(in: env.splitGroup(for: tab.id)?.stackAxis(for: tab.id)) {
                env.movePane(tab.id, toward: edge)
            }
        case .addSplitTrailing, .addSplitLeading:
            guard let group = env.splitGroup(for: tab.id) else { return }
            let edge: SplitEdge
            switch (group.axis, option) {
            case (.horizontal, .addSplitLeading): edge = .left
            case (.horizontal, _): edge = .right
            case (.vertical, .addSplitLeading): edge = .top
            case (.vertical, _): edge = .bottom
            }
            let blankTabID = env.openTab(url: URL(string: "orbit://new-tab")!, in: tab.spaceID, section: .today, activate: false)
            env.addToSplit(tabID: blankTabID, groupID: group.id, edge: edge)
        case .flipToHorizontal, .flipToVertical:
            guard let group = env.splitGroup(for: tab.id), let axis = option.flipTarget else { return }
            env.store.updateSplit(group.id) { $0.convertStack(containing: tab.id, to: axis) }
        case .separateAllTabs:
            guard let group = env.splitGroup(for: tab.id) else { return }
            env.separateAllTabs(group.id)
        case .expandThisPane:
            guard let group = env.splitGroup(for: tab.id) else { return }
            env.separateAllTabs(group.id)
            env.activateTab(tab.id)
        case .separateThisTab:
            env.closeSplitPane(tab.id)
        case .shareSplitView:
            presentShareSheet(forPaneOf: tab, in: env)
        }
    }

    private static func presentShareSheet(forPaneOf tab: Tab, in env: AppEnvironment) {
        let items = shareItems(forPaneOf: tab, in: env)
        guard !items.isEmpty, let anchor = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: items)
        picker.show(relativeTo: .zero, of: anchor, preferredEdge: .minY)
    }

    private static func startSplit(tab: Tab, edge: SplitEdge, in env: AppEnvironment) {
        let blankTabID = env.openTab(url: URL(string: "orbit://new-tab")!, in: tab.spaceID, section: .today, activate: false)
        env.createSplit(existingTabID: tab.id, newTabID: blankTabID, edge: edge)
    }

    static func menuEntries(forPaneOf tab: Tab, in env: AppEnvironment) -> [OrbitContextMenuEntry] {
        var entries: [OrbitContextMenuEntry] = []
        let group = env.splitGroup(for: tab.id)
        let axis = group?.stackAxis(for: tab.id)
        for option in options(forPaneOf: tab, in: env) {
            if option.startsNewGroup && !entries.isEmpty {
                entries.append(.divider())
            }
            entries.append(.item(OrbitContextMenuItem(
                title: option.title(inGroupWith: axis),
                systemImage: option.symbolName(inGroupWith: axis),
                isEnabled: isEnabled(option, forPaneOf: tab, in: env)
            ) {
                perform(option, forPaneOf: tab, in: env)
            }))
            if option.flipTarget != nil, let group {
                let presets = SplitPreset.allCases.map { preset in
                    OrbitContextMenuEntry.item(OrbitContextMenuItem(
                        title: preset.title, systemImage: preset.symbolName,
                        isEnabled: preset.supports(group.tabIDs.count)
                    ) {
                        env.store.updateSplit(group.id) { $0.apply(preset) }
                    })
                }
                entries.append(.item(OrbitContextMenuItem(title: "Layout", systemImage: "rectangle.3.group", submenu: presets)))
            }
        }
        return entries
    }
}

extension SplitPreset {
    var title: String {
        switch self {
        case .sideBySide: "Side by Side"
        case .stacked: "Stacked"
        case .oneAndTwo: "One and Two"
        case .twoAndOne: "Two and One"
        case .grid: "Grid"
        }
    }

    var symbolName: String {
        switch self {
        case .sideBySide: "rectangle.split.2x1"
        case .stacked: "rectangle.split.1x2"
        case .oneAndTwo: "rectangle.leftthird.inset.filled"
        case .twoAndOne: "rectangle.rightthird.inset.filled"
        case .grid: "square.grid.2x2"
        }
    }
}
