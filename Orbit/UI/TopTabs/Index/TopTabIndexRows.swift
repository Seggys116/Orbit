import SwiftUI

extension TopTabIndexBody {
    func line(_ line: TopTabIndexLine, index: Int) -> some View {
        Group {
            switch line.kind {
            case .heading(let name):
                groupHeading(name)
            case .folder(let folder, let open):
                folderRow(folder, open: open)
            case .github(let open):
                folderRow(nil, open: open)
            case .request(let request):
                GitHubPullRequestRowView(pullRequest: request, spaceID: content.space.id, theme: content.space.theme,
                                         depth: 0, onOpen: env.closeTopTabs)
                    .indexFocus(model.focus == .request(request.id))
                    .topTabItem(id: request.id)
            case .tabs(let tabs):
                if tabs.count == 1, let tab = tabs.first {
                    pane(tab, index: index, split: false)
                } else {
                    let shown = tabs.contains { TopTabRowModel.isOnScreen($0.id, in: env) }
                    HStack(spacing: 5) {
                        Image(systemName: "rectangle.split.2x1").foregroundStyle(ink.muted).accessibilityHidden(true)
                        ForEach(tabs) { tab in pane(tab, index: index, split: true, shown: shown) }
                        if shown { TopTabIndexCheck(ink: ink) }
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 36)
                    .background(ink.soft, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .frame(height: 36)
        .overlay(alignment: .leading) {
            if line.depth > 0 { ink.rule.frame(width: 1).offset(x: -3) }
        }
        .padding(.leading, CGFloat(min(5, line.depth)) * 19)
    }

    private func pane(_ tab: Tab, index: Int, split: Bool, shown: Bool = false) -> some View {
        let value = TopTabRowValue(tab: tab, status: TabRowStatus(tab.id, in: env), isUnviewed: env.unviewedTabIDs.contains(tab.id))
        return TopTabIndexPane(value: value, state: model.state(tab.id), model: model, ink: ink, rowInk: TopTabRowInk(content.space.theme), split: split, shown: shown,
            layout: layout, index: index, position: content.positions[tab.id] ?? 1, total: content.groups.total,
            focused: model.focus == .tab(tab.id), sliding: env.topTabs.slideTarget == AnyHashable(tab.id))
            .equatable()
            .id(tab.id)
            .frame(maxWidth: .infinity)
    }

    private func folderRow(_ folder: Folder?, open: Bool) -> some View {
        let stop = folder.map { TopTabIndexStop.folder($0.id) } ?? .github
        let title = folder?.name ?? content.space.githubLiveFolder?.displayName ?? GitHubLiveFolderCopy.defaultFolderName
        let shown = Binding(get: { open }, set: { next in
            guard open != next else { return }
            model.toggle(stop, in: content, openOnly: next)
        })
        return HStack(spacing: 10) {
            Group {
                if let folder {
                    if let icon = folder.icon, folder.iconIsEmoji {
                        Text(icon)
                    } else { Image(systemName: folder.icon ?? (open ? "folder.fill" : "folder")) }
                } else { GitHubMarkShape().fill(ink.accent) }
            }
            .foregroundStyle(ink.accent)
            .frame(width: 16, height: 16)
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(ink.muted)
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .contentShape(Rectangle())
        .indexFocus(model.focus == stop)
        .topTabRowLive { plain in
            plain.topTabFolder(folder, isPresented: shown, axis: .vertical, inline: true)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
        }
        .topTabItem(id: folder.map { AnyHashable($0.id) } ?? AnyHashable("github"))
    }

    private func groupHeading(_ name: String) -> some View {
        let spaceID = content.space.id
        return Text(name)
            .lineLimit(1)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ink.muted)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityLabel("Tab group \(name)")
            .topTabMenu {
                var entries: [OrbitContextMenuEntry] = [
                    .item(.init(title: "Remove Header", systemImage: "text.badge.minus") { env.removeTidyGroup(named: name, in: spaceID) })
                ]
                if content.groups.allowsBookmarks {
                    entries.append(.item(.init(title: "Convert to Folder", systemImage: "folder") {
                        env.convertTidyGroupToFolder(named: name, in: spaceID)
                    }))
                }
                entries.append(.item(.init(title: "Close Tabs in Group", systemImage: "xmark") {
                    env.keepingTopTabKeyboard { env.closeTidyGroup(named: name, in: spaceID) }
                }))
                return entries
            }
    }
}

private struct TopTabIndexCheck: View {
    let ink: TopTabIndexInk

    var body: some View {
        Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.accent)
            .accessibilityHidden(true)
    }
}

private struct TopTabIndexPane: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let value: TopTabRowValue
    let state: TopTabRowItemState
    let model: TopTabIndexModel
    let ink: TopTabIndexInk
    let rowInk: TopTabRowInk
    let split: Bool
    /// The split this pane belongs to is the one on screen.
    let shown: Bool
    let layout: TopTabIndexLayout
    let index: Int
    let position: Int
    let total: Int
    let focused: Bool
    let sliding: Bool
    @State private var preview: NSImage?
    @State private var warm: Task<Void, Never>?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.state === rhs.state && lhs.ink == rhs.ink && lhs.split == rhs.split && lhs.shown == rhs.shown
            && lhs.index == rhs.index && lhs.position == rhs.position && lhs.total == rhs.total
            && lhs.focused == rhs.focused && lhs.sliding == rhs.sliding
    }

    private var tab: Tab { value.tab }
    private var active: Bool { value.status.isActive }
    private var hovering: Bool { state.isHovering || sliding }
    private var trailing: TabRowTrailingAction { .resolve(section: tab.section, isOpen: value.status.isOpen) }
    private var showsClose: Bool { (hovering || active || shown) && !(state.keepsBookmark && trailing == .removeBookmark) }
    private var sounding: Bool { value.status.isAudible || tab.isMuted }

    var body: some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        surface
        .indexFocus(focused)
        .orbitTooltip(state.lacksPreview ? tab.displayTitle : "")
        .onHover { inside in
            if inside { model.hover(tab.id) }
            else if model.hovered == tab.id { model.hover(nil) }
        }
        .task(id: state.isHovering) { await updatePreview() }
        .onDisappear {
            warm?.cancel()
            if model.hovered == tab.id { model.hover(nil) }
        }
        .orbitHoverPopover(isPresented: showsPreview, preferredEdge: .maxX) {
            if let preview { TabHoverPreviewView(tab: tab, image: preview) }
        }
        .topTabRowLive { [tab, position, total, onClose = self.onClose] plain in
            plain.topTabRowRecentPages(tab, isOn: !active)
                .topTabInteractions(tab: tab, position: position, total: total, onPointerClose: onClose)
        }
        .topTabItem(id: tab.id)
        .topTabRowDragAndDrop(tab, axis: .vertical, ink: rowInk)
    }

    private var showsPreview: Binding<Bool> {
        Binding(get: { preview != nil && !active }, set: { if !$0 { preview = nil } })
    }

    private var surface: some View {
        controls
            .padding(.horizontal, split ? 5 : 9)
            .frame(height: split ? 30 : 36)
            .background { plate }
            .background { hitArea }
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                TopTabProgress(id: tab.id).foregroundStyle(ink.accent).padding(.horizontal, 10).padding(.bottom, 1)
            }
    }

    private var plate: some View {
        RoundedRectangle(cornerRadius: split ? 7 : 10)
            .fill(hovering ? ink.tile : active ? ink.active : .clear)
            .shadow(color: .black.opacity(hovering ? 0.06 : 0), radius: 1.5, y: 1)
    }

    private var hitArea: some View {
        OrbitNSActionButton(onClickCount: { _ in TopTabActions(env: env).activate(tab.id) },
                            onPress: { env.prefetchRenderer(for: tab.id) },
                            hitContains: { bounds, point in
                                bounds.contains(point) && (!state.keepsBookmark || point.x < bounds.maxX - 32)
                            }, firesOnRelease: true) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controls: some View {
        HStack(spacing: split ? 4 : 7) {
            title.allowsHitTesting(false)
            if sounding { muteButton }
            if value.isUnviewed && !showsClose {
                Circle().fill(Color(red: 0.13, green: 0.51, blue: 0.94)).frame(width: 7, height: 7).allowsHitTesting(false)
            }
            if active && !split { TopTabIndexCheck(ink: ink).allowsHitTesting(false) }
            if showsClose { closeButton }
        }
    }

    private var title: some View {
        HStack(spacing: split ? 7 : 10) {
            TopTabRowFavicon(tab: tab, size: 16, onDark: ink.dark)
            Text(tab.displayTitle)
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .tracking(-0.07).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if value.status.isPeeking { Image(systemName: "eye").foregroundStyle(ink.muted) }
            if !split && (!hovering || active) && tab.section == .today, let site = TopTabIndexModel.site(of: tab.url) {
                Text(site)
                    .font(.system(size: 11.5)).lineLimit(1)
                    .foregroundStyle(ink.muted).frame(maxWidth: 120, alignment: .trailing)
            }
        }
        .foregroundStyle(ink.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var closeButton: some View {
        OrbitNSActionButton(action: close, firesOnRelease: true) {
            Image(systemName: trailing.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ink.text)
                .frame(width: 20, height: 20)
                .background(hovering ? ink.active : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .orbitTooltip(trailing.help)
    }

    private var muteButton: some View {
        OrbitNSActionButton(action: { TopTabActions(env: env).mute(tab.id) }, firesOnRelease: true) {
            Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(ink.accent).frame(width: 20, height: 20)
        }
        .orbitTooltip(tab.isMuted ? "Unmute" : "Mute")
    }

    private func onClose() {
        model.didClose(tab, index: index, layout: model.layout ?? layout, env: env)
    }

    private func close() {
        if trailing == .removeBookmark {
            guard !state.keepsBookmark, !env.isTabOpen(tab.id) else { return }
            env.removeBookmark(tab.id)
            onClose()
        } else if TopTabActions(env: env).close(tab.id) { onClose() }
    }

    private func updatePreview() async {
        warm?.cancel()
        if preview != nil { model.previewEnded = Date() }
        preview = nil
        state.lacksPreview = false
        guard state.isHovering, !model.freeze.isFrozen, !TopTabRowModel.isOnScreen(tab.id, in: env),
              SidebarHoverPreviewGate.mayOpen else { return }
        warm = TabHoverIntent.warm(tab.id, in: env)
        guard TabRowView.shouldAttemptHoverPreview(section: tab.section),
              SidebarRecentPagesPreviewController.service(for: tab) == nil else { return }
        let follows = Date().timeIntervalSince(model.previewEnded) < OrbitHoverPopoverPointerZone.grace
        try? await Task.sleep(for: follows ? TabHoverIntent.restDelay : .seconds(OrbitMetrics.folderPreviewHoverDelay))
        guard !Task.isCancelled, state.isHovering, SidebarHoverPreviewGate.mayOpen else { return }
        guard let contents = env.webContents[tab.id] else { state.lacksPreview = true; return }
        let size = CGSize(width: OrbitMetrics.tabPreviewWidth * 2, height: OrbitMetrics.tabPreviewHeight * 2)
        let image = await TopTabRowPreview.picture { await contents.capturePreview(rect: nil, size: size) }
        guard !Task.isCancelled, state.isHovering, SidebarHoverPreviewGate.mayOpen,
              !TopTabRowModel.isOnScreen(tab.id, in: env) else { return }
        state.lacksPreview = image == nil
        preview = image
    }
}
