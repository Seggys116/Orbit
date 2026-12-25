import AppKit
import SwiftUI

/// What a slot in the row stands for. Tabs are named only by their id, so that a new title changes nothing here.
enum TopTabRowItem: Equatable {
    case favorite(Favorite, live: TabID?)
    case tab(TabID)
    case split([TabID])
    case folder(Folder)
    case github
    case tidy(String)

    var tabs: [TabID] {
        switch self {
        case .tab(let id): [id]
        case .split(let ids): ids
        case .favorite, .folder, .github, .tidy: []
        }
    }
}

struct TopTabRowSpace: Equatable {
    var id: SpaceID
    var name: String
    var theme: SpaceTheme
    var isTemporary: Bool
    var isIncognito: Bool
    var isTornOff: Bool
    var github: GitHubLiveFolderConfig?

    @MainActor
    init(_ space: Space, env: AppEnvironment) {
        id = space.id
        name = space.name
        theme = space.theme
        isTemporary = space.isTemporary
        isIncognito = env.isIncognito(space)
        isTornOff = env.isTornOffWindow
        github = space.githubLiveFolder
    }

    /// Its name is always written out, never just its icon.
    var isAlwaysNamed: Bool { isTemporary || isIncognito }
}

@MainActor
struct TopTabRowContent: Equatable {
    let space: TopTabRowSpace
    private(set) var items: [TopTabRowSlot: TopTabRowItem] = [:]
    private(set) var favorites: [TopTabRowEntry] = []
    private(set) var pinned: [TopTabRowEntry] = []
    private(set) var today: [TopTabRowEntry] = []
    private(set) var isSplitShowing = false
    private(set) var isCurrentPlaced = false
    let currentID: TabID?
    let total: Int
    let allowsBookmarks: Bool
    let hasPinned: Bool
    let hasSiteProfile: Bool
    let currentWanted: TopTabRowLayout.Wanted?
    private let positions: [TabID: Int]

    init(groups: TopTabGroups, space: Space, env: AppEnvironment) {
        self.space = TopTabRowSpace(space, env: env)
        positions = Dictionary(groups.orderedIDs.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        total = groups.total
        allowsBookmarks = groups.allowsBookmarks
        hasPinned = !groups.pinned.isEmpty
        currentID = groups.currentID
        hasSiteProfile = groups.currentID.map { env.store.siteProfileDropdownSiteKey(forTab: $0) != nil } ?? false
        currentWanted = groups.current.map { TopTabRowMetrics.currentWidth(of: $0, in: env) }
        isSplitShowing = groups.currentID.flatMap(env.splitGroup(for:)).map { $0.tabIDs.count > 1 } ?? false

        var listed = Set(groups.pinned.flatMap(\.allTabIDs))
        for case .rows(let row) in groups.today {
            switch row {
            case .single(let tab): listed.insert(tab.id)
            case .split(_, let tabs): listed.formUnion(tabs.map(\.id))
            }
        }
        for favorite in groups.favorites {
            let live = favorite.liveTabID.flatMap { env.tab($0)?.id }
            // an open favourite is also one of the tabs further on, and only one of the two opens up
            let isCurrent = live != nil && live == currentID && !listed.contains(live!)
            append(.favorite(favorite, live: live), as: .favorite(favorite.id), shape: .icon, to: \.favorites, isCurrent: isCurrent)
        }
        if groups.showsGitHub { append(.github, as: .github, shape: .icon, to: \.pinned) }
        for row in groups.pinnedRows {
            switch row {
            case .single(.tab(let id)):
                if env.tab(id) != nil { append(.tab(id), as: .tab(id), shape: .icon, to: \.pinned, isCurrent: id == currentID) }
            case .single(.folder(let folder)):
                append(.folder(folder), as: .folder(folder.id), shape: .icon, to: \.pinned)
                guard let currentID, !isCurrentPlaced, folder.allTabIDs.contains(currentID) else { continue }
                pinned[pinned.count - 1].holdsCurrent = true
                let block = env.splitBlock(of: currentID).filter { env.tab($0) != nil }
                if let group = env.splitGroup(for: currentID), block.count > 1 {
                    append(.split(block), as: .split(group.id), shape: .split(panes: block.count), to: \.pinned, isCurrent: true)
                } else {
                    append(.tab(currentID), as: .tab(currentID), shape: .icon, to: \.pinned, isCurrent: true)
                }
            case .split(let group, let tabs):
                append(.split(tabs.map(\.id)), as: .split(group.id), shape: .split(panes: tabs.count), to: \.pinned,
                       isCurrent: tabs.contains { $0.id == currentID })
            }
        }
        for (index, item) in groups.today.enumerated() {
            switch item {
            case .header(let name):
                guard groups.today.indices.contains(index + 1), case .rows(let next) = groups.today[index + 1] else { continue }
                let first: Tab
                switch next {
                case .single(let tab): first = tab
                case .split(_, let tabs): first = tabs[0]
                }
                append(.tidy(name), as: .tidy(first.id), shape: .tidy, to: \.today)
            case .rows(.single(let tab)):
                append(.tab(tab.id), as: .tab(tab.id), shape: .tab, to: \.today, isCurrent: tab.id == currentID)
            case .rows(.split(let group, let tabs)):
                append(.split(tabs.map(\.id)), as: .split(group.id), shape: .split(panes: tabs.count), to: \.today,
                       isCurrent: tabs.contains { $0.id == currentID })
            }
        }
    }

    private mutating func append(
        _ item: TopTabRowItem, as slot: TopTabRowSlot, shape: TopTabRowEntry.Shape,
        to list: WritableKeyPath<TopTabRowContent, [TopTabRowEntry]>, isCurrent: Bool = false
    ) {
        guard items[slot] == nil else { return }
        let isCurrent = isCurrent && !isCurrentPlaced
        items[slot] = item
        self[keyPath: list].append(TopTabRowEntry(slot: slot, shape: isCurrent && shape == .icon && !isSplitShowing ? .tab : shape, isCurrent: isCurrent))
        if isCurrent { isCurrentPlaced = true }
    }

    func position(of id: TabID) -> Int { positions[id] ?? 0 }

    /// The slot that opens up to show the page's address. None does while a split is on screen, where each page has its own toolbar.
    var openSlot: TopTabRowSlot? {
        guard !isSplitShowing else { return nil }
        return (favorites + pinned + today).first(where: \.isCurrent)?.slot
    }

    var liveTabs: [UUID: TabID] {
        items.reduce(into: [:]) { result, item in
            if case .favorite(let favorite, let live?) = item.value { result[favorite.id] = live }
        }
    }
}

extension TopTabRowContent {
    struct Circumstances: Equatable {
        var followsCurrent = true
        var iconStarts = TopTabRowLayout.IconStarts()
        var showsAll = false
        var isDragging = false
        var player: TopTabRowLayout.Alternatives?
        var calendar: TopTabRowLayout.Alternatives?
    }

    func input(width: CGFloat, _ circumstances: Circumstances = Circumstances()) -> TopTabRowLayout.Input {
        var input = TopTabRowLayout.Input(width: width, favorites: favorites, pinned: pinned, today: today)
        input.isSplitShowing = isSplitShowing
        input.needsAddress = !isCurrentPlaced
        input.hasSiteProfile = hasSiteProfile
        input.currentWanted = currentWanted
        input.followsCurrent = circumstances.followsCurrent
        input.iconStarts = circumstances.iconStarts
        input.showsAll = circumstances.showsAll
        input.offersFavoriteSlot = circumstances.isDragging && allowsBookmarks && favorites.isEmpty
        input.offersPinnedSlot = circumstances.isDragging && allowsBookmarks && !hasPinned
        input.all = Self.allWidth(total: total)
        input.player = circumstances.player
        input.calendar = circumstances.calendar
        if space.isTornOff {
            input.warning = Self.warningWidths
        } else {
            let name = space.isIncognito ? "Incognito" : space.name
            let named = min(TopTabRowMetrics.spaceWidth(name), TopTabRowMetrics.spaceNameLimit)
            let short = space.isIncognito ? named : space.isTemporary ? min(named, TopTabRowMetrics.spaceNameMinimum) : TopTabRowMetrics.icon
            input.space = .init(short: short, full: named)
        }
        return input
    }

    static func allWidth(total: Int) -> CGFloat {
        (TopTabRowMetrics.textWidth("All \(total)", size: 13, weight: .semibold) + 34).rounded(.up)
    }

    private static let warningWidths = TopTabRowLayout.Alternatives(
        short: TopTabRowMetrics.warningWidth("Temporary"), full: TopTabRowMetrics.warningWidth("Temporary. Closes with this window.")
    )
}

extension TopTabRowMetrics {
    static let spaceNameLimit: CGFloat = 180
    static let spaceNameMinimum: CGFloat = 96

    /// Between the title and the address, on top of what the address keeps around itself.
    static let titleGap: CGFloat = 6
    static let addressSize: CGFloat = 12
    static let addressInset: CGFloat = 4

    static func titleWidth(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width.rounded(.up) + titleGap
    }

    @MainActor
    static func currentWidth(of tab: Tab, in env: AppEnvironment) -> TopTabRowLayout.Wanted {
        let text = ToolbarAddressText.text(for: tab.url, showsFullURL: ToolbarSettings.shared.showsFullURL || DeveloperModeSettings.shared.isEnabled)
        let font = NSFont.systemFont(ofSize: addressSize)
        var address = ((text ?? ToolbarAddressText.placeholder) as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 2 * addressInset + 1
        // counted before the page has said how safe it is, so that the tab does not widen once it does
        if text != nil, !OrbitInternalPageChrome.isDocumentPage(tab.url), env.navigationBox(for: tab.id)?.security != .local {
            address += OrbitToolbarMetrics.addressCopyPillSize + OrbitToolbarMetrics.addressPillGap
        }
        if env.store.siteProfileDropdownSiteKey(forTab: tab.id) != nil {
            address += OrbitToolbarMetrics.siteProfileNameMaxWidth + OrbitToolbarMetrics.addressPillGap + 30
        }
        let rest = address + currentChrome(isSounding: tab.isMuted || env.mediaStates[tab.id]?.isAudible == true)
        let title = titleWidth(tab.displayTitle)
        return .init(whole: title + rest, address: min(title, currentTitleComfortable) + rest)
    }

    static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]).width.rounded(.up)
    }

    // padding 7 and 10, the icon's 16 and the gap of 6, and a point so that the name is never the one to give way
    static func spaceWidth(_ name: String) -> CGFloat { textWidth(name, size: 13, weight: .semibold) + 40 }

    // padding 9 and 5, the clock's 15, two gaps of 8 and the button's 22
    static func warningWidth(_ text: String) -> CGFloat { textWidth(text, size: 12, weight: .semibold) + 68 }

    // padding 7 and 10, the icon's 16 and the gap of 7
    static func calendarWidth(_ text: String) -> CGFloat { textWidth(text, size: 12, weight: .semibold) + 41 }

    static let playerTitleMaximum: CGFloat = 170

    static func playerWidths(title: String, others: Int) -> TopTabRowLayout.Alternatives {
        let count = others > 0 ? textWidth("+\(others)", size: 12, weight: .medium) + 4 : 0
        // padding 6 and 4, the favicon's 15, and a gap of 2 before each button of 22
        let compact = 25 + count
        let name = min(textWidth(title, size: 12, weight: .medium) + 1, playerTitleMaximum) + 15
        return .init(short: compact + 24, full: compact + name + 4 * 24)
    }
}

/// Everything the keyboard and VoiceOver can stand on. Each pane of a split is one of its own.
enum TopTabRowStop: Hashable {
    case space, favorite(UUID), folder(FolderID), github, tab(TabID), address, all, newTab, calendar, player, library
}

struct TopTabRowStops: Equatable {
    var groups: [[TopTabRowStop]] = []

    var all: [TopTabRowStop] { groups.flatMap { $0 } }

    init(groups: [[TopTabRowStop]] = []) { self.groups = groups.filter { !$0.isEmpty } }

    @MainActor
    init(layout: TopTabRowLayout, content: TopTabRowContent) {
        var spaces: [TopTabRowStop] = [], favorites: [TopTabRowStop] = [], pinned: [TopTabRowStop] = []
        var today: [TopTabRowStop] = [], newTab: [TopTabRowStop] = [], player: [TopTabRowStop] = [], library: [TopTabRowStop] = []
        for element in layout.elements {
            switch element.slot {
            case .space: if !content.space.isIncognito { spaces.append(.space) }
            case .favorite(let id): favorites.append(.favorite(id))
            case .folder(let id): pinned.append(.folder(id))
            case .github: pinned.append(.github)
            case .tab, .split:
                let panes = (content.items[element.slot]?.tabs ?? []).map(TopTabRowStop.tab)
                if element.group == .pinned { pinned += panes } else { today += panes }
            case .address: today.append(.address)
            case .all: today.append(.all)
            case .newTab: newTab.append(.newTab)
            case .calendar: if element.content > 0 { player.append(.calendar) }
            case .player: if element.content > 0 { player.append(.player) }
            case .library: library.append(.library)
            default: break
            }
        }
        self.init(groups: [spaces, favorites, pinned, today, newTab, player, library])
    }

    func step(from stop: TopTabRowStop, by delta: Int) -> TopTabRowStop {
        let all = all
        guard let index = all.firstIndex(of: stop) else { return all.first ?? stop }
        return all[min(max(index + delta, 0), all.count - 1)]
    }

    func jump(from stop: TopTabRowStop, by delta: Int) -> TopTabRowStop {
        guard let index = groups.firstIndex(where: { $0.contains(stop) }) else { return all.first ?? stop }
        return groups[(index + delta + groups.count) % groups.count][0]
    }

    /// Where focus goes when `stop` is closed: the next item, or the previous one at the end of its group.
    func afterClosing(_ stop: TopTabRowStop) -> TopTabRowStop? {
        guard let group = groups.first(where: { $0.contains(stop) }), let index = group.firstIndex(of: stop) else { return all.first }
        if index + 1 < group.count, group[index + 1] != .all { return group[index + 1] }
        if index > 0 { return group[index - 1] }
        return all.first { $0 != stop && $0 != .space }
    }
}
