import SwiftUI

extension TopTabIndexBody {
    var pinnedDocument: CGFloat { content.sizing.leadingHeight - (content.playing.isEmpty ? 0 : 80) }

    var leading: some View {
        VStack(spacing: 0) {
            TopTabIndexScroll(viewport: layout.leadingHeight, document: pinnedDocument, dark: ink.dark,
                              track: pinnedTrack, freeze: model.freeze) {
                if content.groups.allowsBookmarks { bookmarks }
            }
            if let tab = content.playing.first { player(tab) }
        }
        .padding(.horizontal, TopTabIndexLayout.inset)
        .padding(.top, 10)
        .padding(.bottom, 11)
    }

    private var bookmarks: some View {
        VStack(spacing: 0) {
            if !content.groups.favorites.isEmpty {
                VStack(spacing: 0) {
                    heading("Favorites") { Spacer() }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(content.groups.favorites) { favorite in
                            favoriteTile(favorite)
                        }
                    }
                    .padding(.horizontal, 3)
                    .padding(.top, 4)
                    .padding(.bottom, 15)
                }
                .topTabRowLive { $0.topTabDrop(axis: .horizontal, target: .favorite(nil)) }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Favorites")
            } else if SidebarDragActivity.shared.isActive {
                heading("Favorites") { Spacer() }
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(ink.rule, style: StrokeStyle(dash: [3])) }
                    .topTabDrop(axis: .horizontal, target: .favorite(nil))
            }
            VStack(spacing: 0) {
                heading("Pinned") {
                    Spacer()
                    Button { SidebarNewItemOption.newFolder.perform(in: env) } label: {
                        Image(systemName: "plus").frame(width: 20, height: 22)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New Folder")
                    .orbitTooltip("New Folder")
                    .topTabItem(id: "new-folder")
                }
                ForEach(Array(content.pinned.enumerated()), id: \.element.id) { index, row in
                    line(row, index: index)
                        .padding(.top, content.gapBeforePin == index ? TopTabIndexLayout.row : 0)
                }
                if content.pinned.isEmpty { TopTabEmptyPinnedSlot() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
            .topTabRowLive { $0.topTabDrop(axis: .vertical, target: .emptyPinned) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pinned")
        }
    }

    private func favoriteTile(_ favorite: Favorite) -> some View {
        let favorites = content.groups.favorites
        let ends = TopTabRowEnds(isFirst: favorites.first?.id == favorite.id, isLast: favorites.last?.id == favorite.id)
        let selected = favorite.liveTabID.map { TopTabRowModel.isOnScreen($0, in: env) } ?? false
        let highlighted = env.topTabs.slideTarget == AnyHashable(favorite.id)
        return TopTabRowFavicon(favorite: favorite, live: favorite.liveTabID.flatMap { env.tab($0)?.faviconURL },
                                size: 25, onDark: ink.dark)
            .frame(maxWidth: .infinity).frame(height: 49)
            .background(selected || highlighted ? ink.active : ink.tile, in: RoundedRectangle(cornerRadius: 13))
            .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
            .contentShape(Rectangle())
            .indexFocus(model.focus == .favorite(favorite.id))
            .topTabRowFavorite(favorite, ends: ends, in: content.space.id, isOnScreen: selected, ink: TopTabRowInk(content.space.theme),
                               onActivate: { model.freeze.reset() })
            .topTabItem(id: favorite.id)
            .orbitTooltip(favorite.title)
    }

    private func player(_ tab: Tab) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Button { TopTabActions(env: env).activate(tab.id) } label: {
                    HStack(spacing: 7) {
                        TopTabRowFavicon(tab: tab, size: 20, onDark: ink.dark)
                        Text(env.nowPlayingLabel(for: tab.id)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                if content.playing.count > 1 {
                    TopTabMenuButton {
                        content.playing.dropFirst().map { other in
                            .item(.init(title: env.nowPlayingLabel(for: other.id)) { TopTabActions(env: env).activate(other.id) })
                        }
                    } label: {
                        Text("+\(content.playing.count - 1)").font(.system(size: 12, weight: .medium)).monospacedDigit()
                            .frame(minWidth: 22, minHeight: 20)
                    }
                    .accessibilityLabel("\(content.playing.count - 1) more playing")
                }
                Button { env.dismissMiniPlayer(for: tab.id) } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide Player")
            }
            HStack(spacing: 0) { SidebarMediaTransportControls(tab: tab, theme: content.space.theme) }
        }
        .padding(10)
        .background(ink.soft, in: RoundedRectangle(cornerRadius: 12))
        .indexFocus(model.focus == .player)
        .topTabItem(id: "player")
        .frame(height: 80, alignment: .bottom)
    }

    var today: some View {
        VStack(spacing: 0) {
            if !layout.compact { todayHeading }
            TopTabIndexScroll(viewport: layout.listHeight, document: layout.documentHeight, dark: ink.dark,
                              track: todayTrack, freeze: model.freeze) {
                VStack(spacing: 0) {
                    if layout.compact {
                        if content.groups.allowsBookmarks { compactBookmarks }
                        else if let tab = content.playing.first { player(tab) }
                        todayHeading
                    }
                    todayLines
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .topTabRowLive { $0.topTabDrop(axis: .vertical, target: .emptyToday) }
            }
        }
        .padding(.horizontal, TopTabIndexLayout.inset)
        .padding(.top, 10)
        .padding(.bottom, 11)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Today")
    }

    private var compactBookmarks: some View {
        VStack(spacing: 0) {
            Button { model.toggle(.bookmarks, in: content) } label: {
                HStack {
                    Text("Favorites & Pinned")
                    Spacer()
                    Image(systemName: content.sizing.expanded ? "chevron.down" : "chevron.right")
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .indexFocus(model.focus == .bookmarks)
            .topTabItem(id: "bookmarks")
            .topTabRowLive { plain in
                plain.topTabDrop(axis: .vertical, target: .emptyPinned) { model.expanded = true }
            }
            if content.sizing.expanded {
                bookmarks.frame(height: pinnedDocument)
            }
            if let tab = content.playing.first { player(tab) }
        }
    }

    private var todayLines: some View {
        TopTabIndexColumns(layout: layout) {
            ForEach(Array(content.today.enumerated()), id: \.element.id) { index, item in
                TopTabIndexScreenLine(track: todayTrack, layout: layout, index: index) { line(item, index: index) }
                    .accessibilitySortPriority(Double(content.today.count - index))
            }
        }
        .overlay(alignment: .topLeading) {
            if layout.columns > 1 {
                ink.rule.frame(width: 1).offset(x: layout.columnWidth + (TopTabIndexLayout.gap - 1) / 2).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var todayHeading: some View {
        let count = content.todayCount
        let phase = TidyTabsCoordinator.shared.phase(for: content.space.id)
        return heading("Today") {
            Text("\(count)").fontWeight(.regular).monospacedDigit()
            Spacer()
            if layout.columns == 2 && layout.overflow {
                TopTabIndexRange(track: todayTrack, layout: layout, tabs: content.today.map { !$0.stops.isEmpty })
            }
            if phase == .tidying { Text("Tidying…") }
            if case .failed(let message) = phase {
                Button { TidyTabsCoordinator.shared.dismissError() } label: { Image(systemName: "exclamationmark.triangle") }
                    .buttonStyle(.plain)
                    .orbitTooltip(message)
            }
            TopTabMenuButton {
                let spaceID = content.space.id
                var entries: [OrbitContextMenuEntry] = []
                if env.shouldShowTidyTabsBroom(in: spaceID) {
                    entries.append(.item(.init(title: "Tidy Tabs", systemImage: "wand.and.stars",
                                               isEnabled: TidyTabsCoordinator.shared.phase(for: spaceID) != .tidying) {
                        TodayDividerTidyAction.perform(spaceID: spaceID, in: env)
                    }))
                }
                entries.append(.item(.init(title: "Clear Today Tabs", systemImage: "arrow.down.to.line", isEnabled: count > 0) {
                    env.keepingTopTabKeyboard { TodayDividerClearAction.perform(spaceID: spaceID, in: env) }
                }))
                return entries
            } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22) }
            .accessibilityLabel("Today Actions")
            .topTabItem(id: "today-actions")
        }
    }

    private func heading<Actions: View>(_ title: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 7) {
            Text(title)
            actions()
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(ink.muted)
        .padding(.horizontal, 9)
        .frame(height: 26)
    }
}

private struct TopTabIndexScreenLine<Content: View>: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let track: TopTabIndexTrack
    let layout: TopTabIndexLayout
    let index: Int
    @ViewBuilder let content: () -> Content

    var body: some View {
        if voiceOver || layout.builds(index, scrolledTo: track.line) {
            content()
        } else {
            Color.clear.frame(height: TopTabIndexLayout.row).accessibilityHidden(true)
        }
    }
}

private struct TopTabIndexRange: View {
    let track: TopTabIndexTrack
    let layout: TopTabIndexLayout
    /// For each line, whether it is a tab rather than a heading.
    let tabs: [Bool]

    var body: some View {
        if let range = layout.numbers(at: track.offset, tabs: tabs) {
            Text("\(range.lowerBound)–\(range.upperBound) of \(tabs.count { $0 })").fontWeight(.regular).monospacedDigit()
        }
    }
}
