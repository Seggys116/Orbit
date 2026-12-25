import CoreGraphics
import Foundation

enum TopTabRowMetrics {
    static let itemHeight: CGFloat = 28
    static let cornerRadius: CGFloat = 8
    static let paneHeight: CGFloat = 22
    static let paneCornerRadius: CGFloat = 6
    static let splitInset: CGFloat = 3

    static let button: CGFloat = 22
    static let icon: CGFloat = 30
    static let iconGlyph: CGFloat = 18
    static let pinnedGlyph: CGFloat = 17
    static let favicon: CGFloat = 16
    static let paneIcon: CGFloat = 24
    static let emptySlot: CGFloat = 32
    static let tidy: CGFloat = 5
    static let dividerHeight: CGFloat = 14
    static let closeButton: CGFloat = 20
    /// How far a tab's buttons reach past the symbols in them.
    static let actionOverhang: CGFloat = 4

    static let groupGap: CGFloat = 8
    static let buttonGap: CGFloat = 4
    static let iconGap: CGFloat = 2
    static let tabGap: CGFloat = 3
    static let newTabGap: CGFloat = 6
    static let leadingGap: CGFloat = 12
    static let trailingPadding: CGFloat = 12
    /// Kept clear for moving the window.
    static let emptyStretch: CGFloat = 40

    static let tabMinimum: CGFloat = 116
    static let tabComfortable: CGFloat = 160
    static let tabMaximum: CGFloat = 210
    static let currentMinimum: CGFloat = 240
    static let currentMaximum: CGFloat = 300
    /// As wide as its title and address may make it, out of room no other tab has a use for.
    static let currentMaximumWithSpare: CGFloat = 480
    static let currentMaximumWithSiteProfile: CGFloat = 380
    /// With no other tab in view there is nothing to line up with, and the empty stretch gets the rest.
    static let currentMaximumAlone: CGFloat = 280
    static let paneMinimum: CGFloat = 90
    static let paneComfortable: CGFloat = 130
    static let paneMaximum: CGFloat = 178

    static let addressMinimumWidth: CGFloat = 230
    /// Narrower than this the current tab is only its icon, until its width may change again.
    static let pageMenuMinimumWidth: CGFloat = 84
    /// What the current tab's title keeps, however long the address is.
    static let currentTitleMinimum: CGFloat = 64
    /// As much of a long title as is read before the rest of a long address.
    static let currentTitleComfortable: CGFloat = 140
    static let siteProfileMinimumWidth: CGFloat = 340
    static let titleMinimumWidth: CGFloat = 60

    static func currentChrome(isSounding: Bool) -> CGFloat {
        8 + favicon + 8 + button + closeButton + 1 + (isSounding ? closeButton : 0)
    }

    /// The address has half the tab, or all but what a title needs to be read.
    static func addressLimit(in content: CGFloat, title: CGFloat, isSounding: Bool = false) -> CGFloat {
        let room = content - currentChrome(isSounding: isSounding)
        let share = min((content * 0.5).rounded(), room - min(title, currentTitleMinimum))
        return max(0, share, room - min(title, currentTitleComfortable))
    }

    static func split(_ panes: Int, pane: CGFloat) -> CGFloat {
        let count = CGFloat(max(panes, 1))
        return count * pane + (count - 1) * tabGap + 2 * splitInset
    }
}

enum TopTabRowSlot: Hashable {
    case windowControls, sidebar, back, forward, reload, space, warning
    case favorite(UUID), github, folder(FolderID), tab(TabID), split(UUID), tidy(TabID), address
    case favoriteSlot, pinnedSlot, divider(Int)
    /// Room something left behind while the rest must not move.
    case blank(Int)
    case all, newTab, gap, calendar, player, library, splitView
}

extension TopTabRowSlot {
    var isDivider: Bool { if case .divider = self { true } else { false } }
}

struct TopTabRowEntry: Equatable {
    enum Shape: Equatable { case icon, tab, split(panes: Int), tidy }

    var slot: TopTabRowSlot
    var shape: Shape
    var isCurrent = false
    /// The folder the current tab stands beside, which it is never shown without.
    var holdsCurrent = false

    var isEssential: Bool { isCurrent || holdsCurrent }
}

/// Where everything in the row goes: widths, which tabs are in view, and what gives way first when it is narrow.
struct TopTabRowLayout: Equatable {
    enum Group: Int, Hashable { case chrome, favorites, pinned, today, controls }

    struct Element: Equatable, Identifiable {
        var slot: TopTabRowSlot
        var group: Group
        var frame: CGRect
        /// From the slot's leading edge to what is drawn in it.
        var leading: CGFloat
        var content: CGFloat

        var id: TopTabRowSlot { slot }
        var contentMidX: CGFloat { frame.minX + leading + content / 2 }
    }

    struct Section: Equatable, Identifiable {
        var id: Group
        var elements: [Element]
    }

    struct Alternatives: Equatable {
        var short: CGFloat
        var full: CGFloat
    }

    struct IconStarts: Equatable {
        var favorites = 0
        var pinned = 0
    }

    /// The width of the current tab with nothing in it cut short, and with only a long title cut.
    struct Wanted: Equatable {
        var whole: CGFloat
        var address: CGFloat
    }

    struct Input: Equatable {
        var width: CGFloat
        var favorites: [TopTabRowEntry] = []
        var pinned: [TopTabRowEntry] = []
        var today: [TopTabRowEntry] = []
        var isSplitShowing = false
        var needsAddress = false
        var hasSiteProfile = false
        var currentWanted: Wanted?
        /// The short form is the icon, or a cut name where one must always be written out.
        var space = Alternatives(short: TopTabRowMetrics.icon, full: TopTabRowMetrics.icon)
        var warning: Alternatives?
        var player: Alternatives?
        var calendar: Alternatives?
        var all: CGFloat = 73
        var offersFavoriteSlot = false
        var offersPinnedSlot = false
        /// Off once the tabs were scrolled by hand, until the current one changes.
        var followsCurrent = true
        var iconStarts = IconStarts()
        /// The button stays while its list is open, even with nothing left to fold away.
        var showsAll = false
    }

    struct Style: Equatable {
        var fullSpace = false
        var fullPlayer = false
        var fullWarning = false
        var fullCalendar = false
    }

    /// Everything that must not move while several tabs are closed in a row: each place with its width, whatever comes to stand in it.
    struct Frozen: Equatable {
        enum Place: Equatable { case item(CGFloat), tidy, address(CGFloat), blank(CGFloat) }

        struct Icon: Equatable {
            var slot: TopTabRowSlot
            var width: CGFloat
        }

        /// The row as it was. Of what is drawn now only the tabs themselves are taken.
        var input: Input
        var style: Style
        var overflows: Bool
        var favorites: [Icon]
        var pinned: [Icon]
        var start: Int
        var run: [Place]
    }

    var elements: [Element]
    /// What the controls around the tabs were laid out for. Older than the tabs while the row is held still.
    var input: Input
    var style: Style
    var start: Int
    var overflows: Bool
    var hiddenIcons: Set<TopTabRowSlot>
    var iconStarts: IconStarts
    var current: TopTabRowSlot?
    var hasMoreAfter: Bool
    var isFrozen: Bool

    var sections: [Section] {
        elements.reduce(into: []) { result, element in
            if result.last?.id == element.group {
                result[result.count - 1].elements.append(element)
            } else {
                result.append(Section(id: element.group, elements: [element]))
            }
        }
    }

    /// What a change of animates. A resize alone does not.
    struct Arrangement: Equatable {
        var slots: [TopTabRowSlot]
        var current: TopTabRowSlot?
        var currentWanted: Wanted?
        var style: Style
        var isFrozen: Bool
    }

    var arrangement: Arrangement {
        Arrangement(slots: elements.map(\.slot), current: current, currentWanted: input.currentWanted, style: style, isFrozen: isFrozen)
    }

    func element(_ slot: TopTabRowSlot) -> Element? { elements.first { $0.slot == slot } }

    func element(atX x: CGFloat) -> Element? {
        elements.first { x >= $0.frame.minX && x < $0.frame.maxX }
    }

    func canScroll(_ group: Group) -> Bool {
        guard overflows, !isFrozen else { return false }
        switch group {
        case .today: return start > 0 || hasMoreAfter
        case .favorites: return input.favorites.contains { hiddenIcons.contains($0.slot) }
        case .pinned: return input.pinned.contains { hiddenIcons.contains($0.slot) }
        case .chrome, .controls: return false
        }
    }

    func isOverTabs(_ x: CGFloat) -> Bool {
        guard let group = element(atX: x)?.group else { return false }
        return group == .favorites || group == .pinned || group == .today
    }

    var runItems: [Element] {
        elements.filter { element in
            guard element.group == .today else { return false }
            switch element.slot {
            case .tab, .split, .address: return true
            default: return false
            }
        }
    }
}

extension TopTabRowLayout {
    static func resolve(_ input: Input, start: Int = 0, frozen: Frozen? = nil) -> TopTabRowLayout {
        if let frozen { return Solver(input: input, today: input.today).layout(frozen: frozen) }
        let address = TopTabRowEntry(slot: .address, shape: .tab, isCurrent: true)
        return Solver(input: input, today: (input.needsAddress ? [address] : []) + input.today).layout(start: start)
    }

    /// The unbroken run of tabs that fits, moved as little as possible from `start` so that it includes the current one.
    static func window(minimums: [CGFloat], room: CGFloat, current: Int?, start: Int) -> Range<Int> {
        let count = minimums.count
        guard count > 0 else { return 0..<0 }
        func end(from first: Int) -> Int {
            var used: CGFloat = 0
            var index = first
            while index < count {
                used += minimums[index] + (index > first ? TopTabRowMetrics.tabGap : 0)
                guard used <= room + 0.01 else { break }
                index += 1
            }
            return index
        }
        var first = min(max(start, 0), count - 1)
        if let current {
            first = min(first, current)
            while first < current, end(from: first) <= current { first += 1 }
        }
        while first > 0, end(from: first - 1) == count { first -= 1 }
        var last = end(from: first)
        if let current { last = max(last, current + 1) }
        return first..<last
    }

    static func grow(_ widths: inout [CGFloat], upTo maximums: [CGFloat], by extra: inout CGFloat) {
        while extra > 0.01 {
            let open = widths.indices.filter { widths[$0] < maximums[$0] - 0.01 }
            guard !open.isEmpty else { return }
            let share = extra / CGFloat(open.count)
            for index in open {
                let added = min(share, maximums[index] - widths[index])
                widths[index] += added
                extra -= added
            }
        }
    }

    private struct Solver {
        typealias M = TopTabRowMetrics
        var input: Input
        var today: [TopTabRowEntry]

        private struct Piece {
            var slot: TopTabRowSlot
            var group: Group
            var content: CGFloat
            var gap: CGFloat
        }

        private var current: TopTabRowEntry? {
            input.favorites.first(where: \.isCurrent) ?? input.pinned.first(where: \.isCurrent) ?? today.first(where: \.isCurrent)
        }

        private var currentIndex: Int? {
            guard let current, let index = today.firstIndex(where: \.isCurrent), today[index] == current else { return nil }
            return index
        }

        private var currentRange: ClosedRange<CGFloat> {
            switch current?.shape {
            case .split(let panes): M.split(panes, pane: M.paneMinimum)...M.split(panes, pane: M.paneMaximum)
            case .icon, .tidy: M.icon...M.icon
            case .tab:
                M.currentMinimum...(input.hasSiteProfile
                    ? min(max(input.currentWanted?.whole ?? M.currentMaximumWithSiteProfile, M.siteProfileMinimumWidth), M.currentMaximumWithSiteProfile)
                    : min(max(input.currentWanted?.whole ?? M.currentMaximum, M.currentMinimum), M.currentMaximum))
            case nil: 0...0
            }
        }

        private func iconWidth(_ entry: TopTabRowEntry) -> CGFloat {
            if case .split(let panes) = entry.shape { return M.split(panes, pane: M.paneIcon) }
            return M.icon
        }

        private func tabWidth(_ entry: TopTabRowEntry, tab: CGFloat, pane: CGFloat) -> CGFloat {
            switch entry.shape {
            case .icon, .tab: tab
            case .split(let panes): M.split(panes, pane: pane)
            case .tidy: M.tidy
            }
        }

        private func spaceWidth(_ style: Style) -> CGFloat {
            if let warning = input.warning { return style.fullWarning ? warning.full : warning.short }
            return style.fullSpace ? input.space.full : input.space.short
        }

        private func playerWidth(_ style: Style) -> CGFloat? {
            input.player.map { style.fullPlayer ? $0.full : $0.short }
        }

        private func calendarWidth(_ style: Style) -> CGFloat? {
            input.calendar.map { style.fullCalendar ? $0.full : $0.short }
        }

        // a torn-off window's warning stands as close to the first tab as the tabs do to each other
        private var firstTabGap: CGFloat { input.warning == nil ? M.groupGap : M.tabGap }

        // the current tab's own width is left out: it shares the room with today's tabs wherever it stands
        private func iconArea(_ entries: [TopTabRowEntry], offersSlot: Bool) -> CGFloat {
            var widths = entries.map { $0.isCurrent && $0 == current ? 0 : iconWidth($0) }
            if offersSlot { widths.append(M.emptySlot) }
            guard !widths.isEmpty else { return 0 }
            return M.groupGap + widths.reduce(0, +) + CGFloat(widths.count - 1) * M.iconGap + M.groupGap + 1
        }

        private func room(_ style: Style, favorites: [TopTabRowEntry], pinned: [TopTabRowEntry], overflows: Bool) -> CGFloat {
            var used = TopTabMetrics.windowControlsTrailingEdge + M.leadingGap + M.button
            if !input.isSplitShowing { used += M.groupGap + 3 * M.button + 2 * M.buttonGap }
            used += M.groupGap + spaceWidth(style)
            used += iconArea(favorites, offersSlot: input.offersFavoriteSlot)
            used += iconArea(pinned, offersSlot: input.offersPinnedSlot)
            used += firstTabGap
            used += overflows || input.showsAll ? M.groupGap + input.all + M.groupGap + M.button : M.newTabGap + M.button
            used += M.groupGap + M.emptyStretch
            if let calendar = calendarWidth(style) { used += M.groupGap + calendar }
            if let player = playerWidth(style) { used += M.groupGap + player }
            used += M.groupGap + M.button
            if !input.isSplitShowing { used += M.groupGap + M.button }
            return input.width - used - M.trailingPadding
        }

        private func demand(current: CGFloat, tab: CGFloat, pane: CGFloat) -> CGFloat {
            let inRun = currentIndex != nil
            let widths = today.enumerated().map { index, entry in
                index == currentIndex ? current : tabWidth(entry, tab: tab, pane: pane)
            }
            return widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * M.tabGap + (inRun ? 0 : current)
        }

        private var styles: [Style] {
            let names = input.warning == nil && input.space.full > input.space.short
            var result: [Style] = []
            if names { result.append(Style(fullSpace: true, fullPlayer: true, fullCalendar: true)) }
            if input.player != nil { result.append(Style(fullPlayer: true, fullCalendar: true)) }
            return result + [Style(fullCalendar: true)]
        }

        func layout(start: Int) -> TopTabRowLayout {
            var favorites = input.favorites
            var pinned = input.pinned
            let range = currentRange

            func fits(_ style: Style, current: CGFloat, tab: CGFloat, pane: CGFloat) -> Bool {
                demand(current: current, tab: tab, pane: pane) <= room(style, favorites: favorites, pinned: pinned, overflows: false) + 0.01
            }

            var style = styles.first {
                fits($0, current: range.upperBound, tab: M.tabComfortable, pane: M.paneComfortable)
            } ?? Style(fullCalendar: true)
            let oneOther = today.contains { !$0.isCurrent && $0.shape != .tidy } ? M.tabGap + M.tabMinimum : 0
            if input.warning != nil {
                var full = style
                full.fullWarning = true
                let roomy = room(full, favorites: favorites, pinned: pinned, overflows: true) >= range.upperBound + oneOther
                if roomy || fits(full, current: range.lowerBound, tab: M.tabMinimum, pane: M.paneMinimum) { style = full }
            }

            let overflows = !fits(style, current: range.lowerBound, tab: M.tabMinimum, pane: M.paneMinimum)
            var hidden: Set<TopTabRowSlot> = []
            var starts = IconStarts()
            func fold(_ entries: inout [TopTabRowEntry], _ first: inout Int, upTo limit: Int) -> Bool {
                let isFirst = first < limit
                guard let index = isFirst ? entries.firstIndex(where: { !$0.isEssential }) : entries.lastIndex(where: { !$0.isEssential })
                else { return false }
                hidden.insert(entries.remove(at: index).slot)
                if isFirst { first += 1 }
                return true
            }
            if overflows {
                func isTight(_ wanted: CGFloat) -> Bool {
                    room(style, favorites: favorites, pinned: pinned, overflows: true) < wanted
                }
                while isTight(range.lowerBound + oneOther) {
                    guard fold(&pinned, &starts.pinned, upTo: input.iconStarts.pinned)
                        || fold(&favorites, &starts.favorites, upTo: input.iconStarts.favorites) else { break }
                }
                if isTight(range.lowerBound) { style.fullCalendar = false }
            }

            let total = max(0, room(style, favorites: favorites, pinned: pinned, overflows: overflows))
            var currentWidth: CGFloat = range.upperBound
            if total - range.upperBound < oneOther {
                currentWidth = total - range.lowerBound >= oneOther ? range.lowerBound : min(range.upperBound, total)
            }
            if !overflows { currentWidth = min(currentWidth, max(range.lowerBound, total - demand(current: 0, tab: M.tabMinimum, pane: M.paneMinimum))) }

            let minimums = today.enumerated().map { index, entry in
                index == currentIndex ? currentWidth : tabWidth(entry, tab: M.tabMinimum, pane: M.paneMinimum)
            }
            let runRoom = max(0, currentIndex == nil ? total - currentWidth : total)
            let visible = Self.trimmed(
                TopTabRowLayout.window(minimums: minimums, room: runRoom,
                                       current: input.followsCurrent ? currentIndex : nil, start: start),
                of: today
            )

            var widths = visible.map { minimums[$0] }
            var spare = max(0, runRoom - widths.reduce(0, +) - CGFloat(max(0, widths.count - 1)) * M.tabGap)
            var currentWidths = [currentWidth]
            let isCurrentInView = current != nil && currentIndex.map(visible.contains) ?? true
            if isCurrentInView {
                var limit = range.upperBound
                let isAlone = overflows && !visible.contains { $0 != currentIndex }
                if isAlone, current?.shape == .tab, currentWidth + spare < M.siteProfileMinimumWidth || !input.hasSiteProfile {
                    limit = min(limit, M.currentMaximumAlone)
                    currentWidths = [min(currentWidth, limit)]
                }
                TopTabRowLayout.grow(&currentWidths, upTo: [limit], by: &spare)
            }
            func grow(tab: CGFloat, pane: CGFloat) {
                if let currentIndex, visible.contains(currentIndex) { widths[currentIndex - visible.lowerBound] = currentWidths[0] }
                let maximums = visible.map { $0 == currentIndex ? currentWidths[0] : tabWidth(today[$0], tab: tab, pane: pane) }
                TopTabRowLayout.grow(&widths, upTo: maximums, by: &spare)
            }
            if isCurrentInView, current?.shape == .tab, let wanted = input.currentWanted {
                func growCurrent(to width: CGFloat) {
                    TopTabRowLayout.grow(&currentWidths, upTo: [max(currentWidths[0], min(width, M.currentMaximumWithSpare))], by: &spare)
                }
                growCurrent(to: wanted.address)
                grow(tab: M.tabComfortable, pane: M.paneComfortable)
                growCurrent(to: wanted.whole)
            }
            grow(tab: M.tabMaximum, pane: M.paneMaximum)

            let run = zip(visible, widths).enumerated().map { offset, item in
                Piece(slot: today[item.0].slot, group: .today, content: item.1, gap: offset == 0 ? firstTabGap : M.tabGap)
            }
            func icons(_ entries: [TopTabRowEntry]) -> [Frozen.Icon] {
                entries.map { Frozen.Icon(slot: $0.slot, width: $0.isCurrent && $0 == current ? currentWidths[0] : iconWidth($0)) }
            }
            return assemble(
                style: style, favorites: icons(favorites), pinned: icons(pinned), run: run,
                start: visible.lowerBound, overflows: overflows, hidden: hidden, iconStarts: starts,
                hasMoreAfter: visible.upperBound < today.count, isFrozen: false
            )
        }

        private static func trimmed(_ range: Range<Int>, of entries: [TopTabRowEntry]) -> Range<Int> {
            var end = range.upperBound
            while end > range.lowerBound, end < entries.count, entries[end - 1].shape == .tidy { end -= 1 }
            return range.lowerBound..<end
        }

        func layout(frozen: Frozen) -> TopTabRowLayout {
            var hidden: Set<TopTabRowSlot> = []
            var blank = 0
            var places = frozen.run
            func held(_ entries: [TopTabRowEntry], in icons: [Frozen.Icon]) -> [Frozen.Icon] {
                let order = entries.map(\.slot)
                let essential = entries.filter(\.isEssential).map(\.slot)
                var slots = icons.map(\.slot)
                var widths = icons.map(\.width)
                // the page just switched to may have been folded away: another icon makes room, and every width stays
                for slot in essential where !slots.contains(slot) {
                    if let last = slots.lastIndex(where: { !essential.contains($0) }) {
                        slots.remove(at: last)
                    } else {
                        let needed = M.icon + (widths.isEmpty ? 2 * M.groupGap + 1 : M.iconGap)
                        // the tabs give up the room, so that their close buttons stay where they are
                        if case .item(let width)? = places.first, width - needed >= M.icon { places[0] = .item(width - needed) }
                        widths.append(M.icon)
                    }
                    let before = order.prefix { $0 != slot }
                    slots.insert(slot, at: slots.lastIndex(where: before.contains).map { $0 + 1 } ?? 0)
                }
                let live = Set(order)
                for index in slots.indices where !live.contains(slots[index]) {
                    slots[index] = .blank(blank)
                    blank += 1
                }
                let icons = zip(slots, widths).map { Frozen.Icon(slot: $0, width: $1) }
                hidden.formUnion(live.subtracting(slots))
                return icons
            }
            let favorites = held(input.favorites, in: frozen.favorites)
            let pinned = held(input.pinned, in: frozen.pinned)

            var start = min(max(0, frozen.start), today.count)
            var filled = fill(places, from: start)
            if input.followsCurrent, let currentIndex {
                if currentIndex < start {
                    start = currentIndex
                    filled = fill(places, from: start)
                } else {
                    while !filled.entries.contains(where: \.isCurrent), start < currentIndex {
                        start += 1
                        filled = fill(places, from: start)
                    }
                }
            }
            let gap = frozen.input.warning == nil ? M.groupGap : M.tabGap
            let run = filled.widths.enumerated().map { index, width -> Piece in
                var slot = filled.entries[index].slot
                if case .blank = slot {
                    slot = .blank(blank)
                    blank += 1
                }
                return Piece(slot: slot, group: .today, content: width, gap: index == 0 ? gap : M.tabGap)
            }
            var solver = Solver(input: frozen.input, today: today)
            solver.input.width = input.width
            solver.input.favorites = input.favorites
            solver.input.pinned = input.pinned
            return solver.assemble(
                style: frozen.style, favorites: favorites, pinned: pinned, run: run,
                start: start, overflows: frozen.overflows, hidden: hidden, iconStarts: input.iconStarts,
                hasMoreAfter: filled.end < today.count, isFrozen: true
            )
        }

        private struct Filled {
            var entries: [TopTabRowEntry] = []
            var widths: [CGFloat] = []
            var end = 0
        }

        private func fill(_ places: [Frozen.Place], from start: Int) -> Filled {
            let empty = TopTabRowEntry(slot: .blank(0), shape: .tab)
            var filled = Filled(end: start)
            for place in places {
                var entry = empty
                let width: CGFloat
                switch place {
                case .blank(let room): width = room
                case .address(let room):
                    width = room
                    if input.needsAddress { entry = TopTabRowEntry(slot: .address, shape: .tab, isCurrent: true) }
                case .tidy:
                    width = M.tidy
                    if today.indices.contains(filled.end), today[filled.end].shape == .tidy {
                        entry = today[filled.end]
                        filled.end += 1
                    }
                case .item(let room):
                    width = room
                    // a group that lost its place among the closed tabs goes without its line for now
                    while today.indices.contains(filled.end), today[filled.end].shape == .tidy { filled.end += 1 }
                    if today.indices.contains(filled.end) {
                        entry = today[filled.end]
                        filled.end += 1
                    }
                }
                filled.entries.append(entry)
                filled.widths.append(width)
            }
            return filled
        }

        private func assemble(
            style: Style, favorites: [Frozen.Icon], pinned: [Frozen.Icon], run: [Piece],
            start: Int, overflows: Bool, hidden: Set<TopTabRowSlot>, iconStarts: IconStarts, hasMoreAfter: Bool, isFrozen: Bool
        ) -> TopTabRowLayout {
            var pieces = [Piece(slot: .windowControls, group: .chrome, content: TopTabMetrics.windowControlsTrailingEdge, gap: 0)]
            func add(_ slot: TopTabRowSlot, _ group: Group, _ content: CGFloat, gap: CGFloat = M.groupGap) {
                pieces.append(Piece(slot: slot, group: group, content: content, gap: gap))
            }
            func addIcons(_ icons: [Frozen.Icon], _ group: Group, empty: TopTabRowSlot?, divider: Int) {
                for (index, icon) in icons.enumerated() {
                    add(icon.slot, group, icon.width, gap: index == 0 ? M.groupGap : M.iconGap)
                }
                if let empty { add(empty, group, M.emptySlot, gap: icons.isEmpty ? M.groupGap : M.iconGap) }
                if !icons.isEmpty || empty != nil { add(.divider(divider), group, 1) }
            }

            add(.sidebar, .chrome, M.button, gap: M.leadingGap)
            if !input.isSplitShowing {
                add(.back, .chrome, M.button)
                add(.forward, .chrome, M.button, gap: M.buttonGap)
                add(.reload, .chrome, M.button, gap: M.buttonGap)
            }
            add(input.warning == nil ? .space : .warning, .chrome, spaceWidth(style))
            addIcons(favorites, .favorites, empty: input.offersFavoriteSlot ? .favoriteSlot : nil, divider: 0)
            addIcons(pinned, .pinned, empty: input.offersPinnedSlot ? .pinnedSlot : nil, divider: 1)
            pieces += run
            let showsAll = overflows || input.showsAll
            if showsAll { add(.all, .controls, input.all) }
            add(.newTab, .controls, M.button, gap: showsAll || run.isEmpty ? M.groupGap : M.newTabGap)
            let stretch = pieces.count
            add(.gap, .controls, 0)
            // both are placed even when they have nothing to show, so that they can ask for room once they do
            let calendar = calendarWidth(style), player = playerWidth(style)
            add(.calendar, .controls, calendar ?? 0, gap: calendar == nil ? 0 : M.groupGap)
            add(.player, .controls, player ?? 0, gap: player == nil ? 0 : M.groupGap)
            add(.library, .controls, M.button)
            if !input.isSplitShowing { add(.splitView, .controls, M.button) }
            let used = pieces.reduce(0) { $0 + $1.gap + $1.content } + M.trailingPadding
            pieces[stretch].content = max(0, input.width - used)

            var elements: [Element] = []
            var end: CGFloat = 0
            var edge: CGFloat = 0
            for (index, piece) in pieces.enumerated() {
                let content = end + piece.gap
                end = content + piece.content
                let next: CGFloat
                if index == 0 {
                    next = end
                } else if index + 1 < pieces.count {
                    next = end + pieces[index + 1].gap / 2
                } else {
                    next = max(end, input.width)
                }
                elements.append(Element(
                    slot: piece.slot, group: piece.group,
                    frame: CGRect(x: edge, y: 0, width: next - edge, height: TopTabMetrics.rowHeight),
                    leading: content - edge, content: piece.content
                ))
                edge = next
            }
            return TopTabRowLayout(
                elements: elements, input: input, style: style, start: start, overflows: overflows, hiddenIcons: hidden, iconStarts: iconStarts,
                current: current?.slot, hasMoreAfter: hasMoreAfter, isFrozen: isFrozen
            )
        }
    }
}

extension TopTabRowLayout {
    /// Holds this layout still for the closes that follow. Pass nil when the closed tab leaves its slot in place.
    func freezing(closing slot: TopTabRowSlot?) -> Frozen {
        typealias M = TopTabRowMetrics
        let shown = elements.filter { $0.group == .today }
        var run = shown.map { element -> Frozen.Place in
            switch element.slot {
            case .address: .address(element.content)
            case .tidy: .tidy
            case .blank: .blank(element.content)
            default: .item(element.content)
            }
        }
        if let slot, !hasMoreAfter, slot == runItems.last?.slot, let position = shown.firstIndex(where: { $0.slot == slot }) {
            // the edge under the pointer stays, and what is left widens toward it
            var end = position
            if end > 0, run[end - 1] == .tidy { end -= 1 }
            let rest = run[(position + 1)...]
            var spare = shown[position].frame.minX + shown[position].leading + shown[position].content
            if end > 0 { spare -= shown[end - 1].frame.minX + shown[end - 1].leading + shown[end - 1].content }
            let items = run.indices[..<end].filter { if case .item = run[$0] { true } else { false } }
            if !items.isEmpty {
                run = Array(run[..<end])
                var widths = items.map { shown[$0].content }
                let maximums = widths.map { max($0, M.tabMaximum) }
                Self.grow(&widths, upTo: maximums, by: &spare)
                for (index, width) in zip(items, widths) { run[index] = .item(width) }
                if spare > M.tabGap {
                    if case .blank(let room)? = run.first {
                        run[0] = .blank(room + spare)
                    } else {
                        run.insert(.blank(spare - M.tabGap), at: 0)
                    }
                }
                run += rest
            }
        }

        func icons(_ group: Group) -> [Frozen.Icon] {
            elements.filter { $0.group == group && !$0.slot.isDivider && $0.slot != .pinnedSlot && $0.slot != .favoriteSlot }
                .map { Frozen.Icon(slot: $0.slot, width: $0.content) }
        }
        var input = input
        input.offersFavoriteSlot = false
        input.offersPinnedSlot = false
        // at rest the address field is counted as the first of the tabs, here it is a place of its own
        let first = !isFrozen && input.needsAddress ? max(0, start - 1) : start
        return Frozen(input: input, style: style, overflows: overflows, favorites: icons(.favorites), pinned: icons(.pinned), start: first, run: run)
    }
}
