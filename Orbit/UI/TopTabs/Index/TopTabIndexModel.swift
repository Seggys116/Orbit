import SwiftUI

enum TopTabIndexStop: Hashable {
    case space(SpaceID), favorite(UUID), folder(FolderID), github, request(String), tab(TabID)
    case newTab, player, library, downloads, sidebar, search, bookmarks
}

struct TopTabIndexLine: Identifiable {
    enum Kind {
        case folder(Folder, Bool), github(Bool), request(GitHubPullRequest), tabs([Tab]), heading(String)
    }

    let kind: Kind
    var depth = 0
    /// Which of the headings with this name it is.
    var occurrence = 0

    var stops: [TopTabIndexStop] {
        switch kind {
        case .folder(let folder, _): [.folder(folder.id)]
        case .github: [.github]
        case .request(let request): [.request(request.id)]
        case .tabs(let tabs): tabs.map { .tab($0.id) }
        case .heading: []
        }
    }

    var id: String {
        if case .heading(let name) = kind { return "heading-\(occurrence)-" + name }
        return String(describing: stops.first)
    }
}

@MainActor
struct TopTabIndexContent {
    let space: Space
    let groups: TopTabGroups
    let spaces: [Space]
    let pinned: [TopTabIndexLine]
    let gapBeforePin: Int?
    let today: [TopTabIndexLine]
    let current: TopTabIndexStop?
    let positions: [TabID: Int]
    let requests: [GitHubPullRequest]
    let playing: [Tab]
    let sizing: TopTabIndexLayout.Content
    var todayCount: Int { today.filter { !$0.stops.isEmpty }.count }

    init(env: AppEnvironment, space: Space, model: TopTabIndexModel) {
        self.space = space
        let groups = TopTabGroups(env: env, space: space)
        self.groups = groups
        spaces = env.isTornOffWindow || env.isIncognito(space) ? [] : [space] + env.pagerSpaces.filter { $0.id != space.id }
        playing = env.nowPlayingTabs
        positions = Dictionary(uniqueKeysWithValues: groups.orderedIDs.enumerated().map { ($1, $0 + 1) })
        let currentFavorite = groups.favorites.first { $0.liveTabID != nil && $0.liveTabID == groups.currentID }
        current = currentFavorite.map { .favorite($0.id) } ?? groups.currentID.map(TopTabIndexStop.tab)
        var list: [TopTabIndexLine] = []
        func append(_ rows: [SidebarSplitRowGroup<SidebarNode>], depth: Int) {
            for row in rows {
                switch row {
                case .single(.folder(let folder)):
                    let selected = groups.currentID.map { folder.allTabIDs.contains($0) } ?? false
                    let open = model.expansion[folder.id] ?? (selected || folder.isExpanded)
                    list.append(.init(kind: .folder(folder, open), depth: depth))
                    if open {
                        append(groupedSidebarRows(folder.children, tab: env.tab, splitGroup: env.splitGroup(for:)), depth: depth + 1)
                    }
                case .single(.tab(let id)):
                    if let tab = env.tab(id) { list.append(.init(kind: .tabs([tab]), depth: depth)) }
                case .split(_, let tabs):
                    list.append(.init(kind: .tabs(tabs), depth: depth))
                }
            }
        }
        requests = groups.showsGitHub ? GitHubLiveFolderVisibility.pullRequests(config: space.githubLiveFolder, store: .shared) : []
        if groups.showsGitHub {
            list.append(.init(kind: .github(model.githubOpen)))
            if model.githubOpen { list += requests.map { .init(kind: .request($0), depth: 1) } }
        }
        append(groups.pinnedRows, depth: 0)
        pinned = list
        if model.freeze.isFrozen, let index = model.removedPin, list.indices.contains(index),
           case .folder = list[index].kind {
            gapBeforePin = index
        } else {
            gapBeforePin = nil
        }
        var headings: [String: Int] = [:]
        today = groups.today.map { item in
            switch item {
            case .header(let name):
                headings[name, default: 0] += 1
                return .init(kind: .heading(name), occurrence: headings[name] ?? 1)
            case .rows(.single(let tab)): return .init(kind: .tabs([tab]))
            case .rows(.split(_, let tabs)): return .init(kind: .tabs(tabs))
            }
        }
        let viewingBookmark = currentFavorite != nil || groups.current?.section == .pinned
        sizing = .init(today: today.count, bookmarks: groups.allowsBookmarks, favorites: groups.favorites.count,
                       pinned: max(pinned.count, model.freeze.isFrozen ? model.pinnedSlots : 0),
                       player: !playing.isEmpty, expanded: model.expanded ?? viewingBookmark)
    }

    func stops(_ layout: TopTabIndexLayout) -> [TopTabIndexStop] { order(layout).flatMap { $0 } }

    func order(_ layout: TopTabIndexLayout) -> [[TopTabIndexStop]] {
        let visible = !layout.compact || sizing.expanded
        var favorites: [TopTabIndexStop] = visible ? groups.favorites.map { .favorite($0.id) } : []
        if layout.compact && groups.allowsBookmarks { favorites.insert(.bookmarks, at: 0) }
        let sections: [[TopTabIndexStop]] = [
            spaces.prefix(layout.compact || space.isTemporary ? 1 : spaces.count).map { .space($0.id) },
            favorites, visible ? pinned.flatMap(\.stops) : [], today.flatMap(\.stops),
            [.newTab], playing.isEmpty ? [] : [.player], [.library, .downloads, .sidebar, .search]
        ]
        return sections.filter { !$0.isEmpty }
    }
}

@MainActor
@Observable
final class TopTabIndexModel {
    let freeze = TopTabLayoutFreeze()
    var expansion: [FolderID: Bool] = [:]
    var expanded: Bool?
    var githubOpen = false
    var spaceMenu = false
    var focus: TopTabIndexStop?
    @ObservationIgnored weak var todayTrack: TopTabIndexTrack?
    @ObservationIgnored var layout: TopTabIndexLayout?
    @ObservationIgnored private(set) var pinnedSlots = 0
    @ObservationIgnored private(set) var removedPin: Int?
    @ObservationIgnored private(set) var hovered: TabID?
    @ObservationIgnored var previewEnded = Date.distantPast
    @ObservationIgnored private var states: [TabID: TopTabRowItemState] = [:]

    func state(_ id: TabID) -> TopTabRowItemState {
        if let state = states[id] { return state }
        let state = TopTabRowItemState()
        states[id] = state
        return state
    }

    func hover(_ id: TabID?) {
        guard hovered != id else { return }
        if let hovered {
            state(hovered).isHovering = false
            state(hovered).keepsBookmark = false
        }
        hovered = id
        if let id { state(id).isHovering = true }
        freeze.pointerMoved(to: id == nil ? nil : freeze.pointer)
    }

    func didClose(_ tab: Tab, index: Int, layout: TopTabIndexLayout, env: AppEnvironment) {
        let frame = env.topTabs.frame(ofItem: tab.id)
        let event = NSApp.currentEvent
        let eventPoint = event.flatMap { event in event.window.flatMap { TopTabRowWindow.point(event.locationInWindow, in: $0) } }
        let point = eventPoint.flatMap { point in frame?.contains(point) == true ? point : nil }
            ?? CGPoint(x: (frame?.maxX ?? 19) - 19, y: frame?.midY ?? 0)
        if !freeze.isFrozen {
            removedPin = nil
            pinnedSlots = layout.pinnedSlots
        }
        if tab.section == .pinned {
            if env.tab(tab.id)?.section == .pinned { state(tab.id).keepsBookmark = true }
            else { removedPin = index }
        }
        let count = max(layout.slots, index + 1)
        freeze.pointerClosed(at: index, count: count, layout: .init(width: layout.size.width, columns: layout.columns,
            scrollOffset: todayTrack?.offset ?? 0, height: layout.size.height, slots: layout.slots, currentID: env.activeTabID), pointer: point)
        refreshHover(env: env)
    }

    func refreshHover(env: AppEnvironment) {
        guard freeze.isFrozen else { return }
        DispatchQueue.main.async { [weak self, weak env] in
            guard let self, let env, self.freeze.isFrozen, let point = self.freeze.pointer else { return }
            let id = env.topTabs.items(at: point).compactMap { item -> UUID? in
                guard let id = item.base as? UUID, let tab = env.tab(id), tab.section != .archived else { return nil }
                return id
            }.first
            self.hover(id)
            if id == nil { self.freeze.pointerMoved(to: nil) }
        }
    }

    /// The name of a website. Orbit's own pages, files and extensions have none.
    static func site(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Something took the focused item away: a click, another window, or a folder that closed over it.
    func keepFocus(from before: [TopTabIndexStop], to now: [TopTabIndexStop], current: TopTabIndexStop?) {
        guard let focus, !now.contains(focus) else { return }
        let left = Set(now)
        guard let index = before.firstIndex(of: focus) else { return self.focus = current }
        self.focus = before[index...].first(where: left.contains) ?? before[..<index].last(where: left.contains) ?? current
    }

    func toggle(_ stop: TopTabIndexStop, in content: TopTabIndexContent, openOnly: Bool = false) {
        freeze.reset()
        if focus != nil { focus = stop }
        switch stop {
        case .folder(let id):
            guard let line = content.pinned.first(where: { $0.stops.contains(stop) }),
                  case .folder(_, let open) = line.kind else { return }
            expansion[id] = openOnly || !open
        case .github: githubOpen = openOnly || !githubOpen
        case .bookmarks: expanded = openOnly || !content.sizing.expanded
        default: break
        }
    }

    func handle(_ key: TopTabRowKey, content: TopTabIndexContent, layout: TopTabIndexLayout, env: AppEnvironment) {
        freeze.reset()
        let order = content.order(layout)
        let all = order.flatMap { $0 }
        let current = focus.flatMap { all.contains($0) ? $0 : nil } ?? content.current ?? all.first ?? .newTab
        let index = all.firstIndex(of: current) ?? 0
        let group = order.firstIndex { $0.contains(current) } ?? 0
        switch key {
        case .type(let text): env.presentCommandBar(typing: text)
        case .group(let backward): focus = order[(group + order.count + (backward ? -1 : 1)) % order.count].first
        case .home: focus = all.first
        case .end: focus = all.last
        case .down, .up:
            if key == .down {
                if case .folder(let id) = current, let line = content.pinned.first(where: { $0.stops.contains(current) }),
                   case .folder(_, false) = line.kind { expansion[id] = true; return }
                if current == .github && !githubOpen { githubOpen = true; return }
                if current == .bookmarks && !content.sizing.expanded { expanded = true; return }
            }
            focus = all[min(all.count - 1, max(0, index + (key == .down ? 1 : -1)))]
        case .left, .right:
            let sign = key == .left ? -1 : 1
            if let i = content.today.firstIndex(where: { $0.stops.contains(current) }) {
                if let target = layout.horizontal(from: i, by: sign, count: content.today.count) {
                    focus = content.today[target...].first { !$0.stops.isEmpty }?.stops.first ?? current
                } else if sign < 0 && !layout.compact {
                    let pins = content.pinned.flatMap(\.stops)
                    focus = pins.isEmpty ? current : pins[min(layout.location(i).row, pins.count - 1)]
                }
            } else if let i = content.pinned.firstIndex(where: { $0.stops.contains(current) }), sign > 0, !content.today.isEmpty {
                focus = content.today[min(i, layout.capacity - 1, content.today.count - 1)...].first { !$0.stops.isEmpty }?.stops.first ?? current
            } else if let i = order[group].firstIndex(of: current), order[group].indices.contains(i + sign) {
                focus = order[group][i + sign]
            }
        case .delete:
            guard case .tab(let id) = current, TopTabActions(env: env).close(id) else { return }
            let peers = order[group]
            if let i = peers.firstIndex(of: current), peers.count > 1 {
                focus = peers[i == peers.count - 1 ? i - 1 : i + 1]
            } else { focus = all.first { $0 != current } }
        case .open: activate(current, content: content, env: env)
        }
    }

    private func activate(_ stop: TopTabIndexStop, content: TopTabIndexContent, env: AppEnvironment) {
        let actions = TopTabActions(env: env)
        switch stop {
        case .space(let id):
            if id == content.space.id { spaceMenu = true } else { env.selectSpace(id) }
        case .favorite(let id):
            if let favorite = content.groups.favorites.first(where: { $0.id == id }) { actions.activate(favorite, in: content.space.id) }
        case .tab(let id): actions.activate(id)
        case .folder, .github, .bookmarks: toggle(stop, in: content)
        case .request(let id):
            if let request = content.requests.first(where: { $0.id == id }) {
                env.closeTopTabs()
                _ = env.openTab(url: request.url, in: content.space.id)
            }
        case .player: if let tab = content.playing.first { actions.activate(tab.id) }
        case .newTab: env.closeTopTabs(); SidebarNewTabRowAction.perform(in: env)
        case .library: env.closeTopTabs(); env.toggleLibrary()
        case .downloads: env.closeTopTabs(); env.openLibrary(section: .downloads)
        case .sidebar: env.perform(.toggleSidebar)
        case .search: env.presentCommandBar(typing: "")
        }
    }
}
