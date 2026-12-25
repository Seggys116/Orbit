import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SpaceSwitcherPagerView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(SpaceSwitchState.self) private var switching: SpaceSwitchState?
    var theme: SpaceTheme

    var sizeScale: CGFloat = 1

    @State private var restTask: Task<Void, Never>?
    @State private var restingSpaceID: SpaceID?

    @State private var tabDropTargetID: SpaceID?
    @State private var isEditPresented = false
    @State private var editingSpaceID: SpaceID?
    @State private var mouseDragOffset: CGFloat = 0

    @State private var isIconChooserPresented = false
    @State private var iconChooserSpaceID: SpaceID?
    @State private var isThemeEditorPresented = false
    @State private var themeEditorSpaceID: SpaceID?

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeDragDisabled
    #endif

    private var orderedSpaces: [Space] { env.pagerSpaces }

    static let mouseDragCommitThreshold: CGFloat = 46

    private var hasSomethingToSwitchBetween: Bool { orderedSpaces.count > 1 }

    // Always renders, even at one Space; do not gate this behind a Space-count check.
    var body: some View {
        pager
    }

    private var pager: some View {
        HStack(spacing: OrbitMetrics.spacePagerDotSpacing * sizeScale) {
            ForEach(Array(orderedSpaces.enumerated()), id: \.element.id) { index, space in
                dot(for: space, index: index)
            }
        }
        .padding(OrbitMetrics.spacePagerContainerPadding * sizeScale)
        .background(
            Capsule()
                .fill(Color.clear)
                .contentShape(Capsule())
                // .simultaneousGesture, not .gesture: a plain .gesture() competed with each dot's Button tap, and a click with a few points of jitter could lose to this DragGesture and be swallowed; simultaneous recognition still pages on a real drag while a dot tap always reaches its Button.
                .simultaneousGesture(mouseDragGesture)
        )
        .offset(x: mouseDragOffset * 0.3)
        .popover(isPresented: $isEditPresented) {
            if let editingSpaceID {
                SpaceEditPopover(spaceID: editingSpaceID) { isEditPresented = false }
            }
        }
        .popover(isPresented: $isIconChooserPresented) {
            if let iconChooserSpaceID {
                SpaceIconChooserView { icon in
                    env.store.setIcon(icon, forSpace: iconChooserSpaceID)
                    isIconChooserPresented = false
                }
            }
        }
        .popover(isPresented: $isThemeEditorPresented) {
            if let themeEditorSpaceID, let space = env.space(themeEditorSpaceID) {
                ThemeEditorView(
                    theme: Binding(
                        get: { env.space(themeEditorSpaceID)?.theme ?? space.theme },
                        set: { env.updateSpaceTheme(themeEditorSpaceID, theme: $0) }
                    ),
                    spaceID: themeEditorSpaceID,
                    onDone: { isThemeEditorPresented = false }
                )
            }
        }
    }


    private func dot(for space: Space, index: Int) -> some View {
        // Plain .onTapGesture, not Button: a Button's tap raced .onDrag below on a click's few points of jitter and lost (measured in SpacePagerClickReliabilityTests); .onTapGesture is what coexists with a drag source.
        let base = SpacePagerIconButton(
            space: space,
            theme: theme,
            index: index,
            activeIndex: orderedSpaces.firstIndex { $0.id == env.activeSpace?.id },
            sizeScale: sizeScale,
            isDropTarget: tabDropTargetID == space.id
        )
        .onHover { hoverChanged($0, over: space.id) }
        .onTapGesture {
            withOrbitAnimation(OrbitMotion.dramatic) { env.selectSpace(space.id) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(space.name)
        .orbitTooltip(space.name)
        .orbitAnimation(OrbitMotion.quick, value: tabDropTargetID)

        return Group {
            #if DEBUG
            if screenshotModeDragDisabled {
                base
            } else {
                decoratedDot(base, space: space, index: index)
            }
            #else
            decoratedDot(base, space: space, index: index)
            #endif
        }
    }

    private func decoratedDot(_ base: some View, space: Space, index: Int) -> some View {
        base
            // .onDrag, not .draggable: .draggable's recognizer raced this dot's tap on pointer jitter and swallowed clicks (measured in SpacePagerClickReliabilityTests); .dropDestination(for:) still decodes whatever .onDrag provides.
            .onDrag {
                Self.itemProvider(for: SpacePagerDragPayload(spaceID: space.id))
            } preview: {
                SpaceIconView(
                    icon: Self.pagerIcon(for: space),
                    size: OrbitMetrics.spacePagerDotSize,
                    foregroundColor: theme.readableForeground
                )
                .padding(4)
            }
            .dropDestination(for: SpacePagerDragPayload.self) { items, _ in
                guard let item = items.first, item.spaceID != space.id else { return false }
                Self.reorder(dragged: item.spaceID, onto: space.id, env: env)
                return true
            } isTargeted: { _ in }
            .sidebarPayloadDropDestination { items, _ in
                guard let item = items.first else { return false }
                let tabID: TabID?
                switch item.kind {
                case .favorite:
                    tabID = env.resolvedTab(forFavorite: item.nodeID, in: item.spaceID)
                case .todayTab, .pinnedNode:
                    tabID = item.nodeID
                }
                guard let tabID else { return false }
                env.moveTab(tabID, toSpace: space.id, section: .today)
                return true
            } isTargeted: { targeted in
                tabDropTargetID = targeted ? space.id : (tabDropTargetID == space.id ? nil : tabDropTargetID)
            }
            .orbitRightClickMenu { dotMenuEntries(space: space, index: index) }
    }

    private func dotMenuEntries(space: Space, index: Int) -> [OrbitContextMenuEntry] {
        Self.menuEntries(space: space, index: index, env: env) { action in
            switch action {
            case .rename:
                editingSpaceID = space.id
                isEditPresented = true
            case .icon:
                iconChooserSpaceID = space.id
                isIconChooserPresented = true
            case .theme:
                themeEditorSpaceID = space.id
                isThemeEditorPresented = true
            }
        }
    }

    enum Editor: String, Identifiable {
        case rename, icon, theme
        var id: String { rawValue }
    }

    static func menuEntries(space: Space, index: Int, env: AppEnvironment, edit: @escaping (Editor) -> Void) -> [OrbitContextMenuEntry] {
        let orderedSpaces = env.pagerSpaces
        let entries: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: "New Folder", systemImage: "folder.badge.plus") {
                env.createFolder(name: "New Folder", in: space.id)
            }),
            .item(OrbitContextMenuItem(title: "Paste as New Tab", systemImage: "doc.on.clipboard") {
                pasteAsNewTab(into: space.id, env: env)
            }),
            .divider(),
            .item(OrbitContextMenuItem(title: "Rename Space", systemImage: "pencil") {
                edit(.rename)
            }),
            .item(OrbitContextMenuItem(title: "Change Icon…", systemImage: "face.smiling") {
                edit(.icon)
            }),
            .item(OrbitContextMenuItem(title: "Theme…", systemImage: "paintpalette") {
                edit(.theme)
            }),
            .divider(),
            .item(OrbitContextMenuItem(title: "Duplicate", systemImage: "plus.square.on.square") {
                env.store.duplicateSpace(space.id)
            }),
            .divider(),
            .item(OrbitContextMenuItem(title: "Move Left", systemImage: "arrow.left", isEnabled: index != 0) {
                env.store.moveSpaceLeft(space.id)
            }),
            .item(OrbitContextMenuItem(title: "Move Right", systemImage: "arrow.right", isEnabled: index != orderedSpaces.count - 1) {
                env.store.moveSpaceRight(space.id)
            }),
            .divider(),
            .item(OrbitContextMenuItem(
                title: "Delete",
                systemImage: "trash",
                isEnabled: orderedSpaces.filter { !$0.isTemporary }.count > 1,
                isDestructive: true
            ) {
                env.deleteSpace(space.id)
            }),
        ]
        guard space.isTemporary else { return entries }
        return entries.removingItems(titled: ["New Folder", "Duplicate", "Delete"])
    }

    private static func pasteAsNewTab(into spaceID: SpaceID, env: AppEnvironment) {
        guard let string = NSPasteboard.general.string(forType: .string) else { return }
        guard let url = env.resolveTypedInput(string) else { return }
        env.openTab(url: url, in: spaceID)
    }

    // Moving between icons can report the new one's entry before the old one's exit, which must not cancel it.
    private func hoverChanged(_ hovering: Bool, over spaceID: SpaceID) {
        guard let switching, hovering || restingSpaceID == spaceID else { return }
        restTask?.cancel()
        restTask = hovering ? switching.prepareAfterRest(on: spaceID, in: env) : nil
        restingSpaceID = hovering ? spaceID : nil
    }


    static func reorder(dragged draggedID: SpaceID, onto targetID: SpaceID, env: AppEnvironment) {
        var ids = env.pagerSpaces.map(\.id)
        guard let from = ids.firstIndex(of: draggedID), let to = ids.firstIndex(of: targetID) else { return }
        ids.remove(at: from)
        ids.insert(draggedID, at: to)
        withOrbitAnimation(OrbitMotion.interactive) {
            env.reorderSpaces(ids)
        }
    }


    // minimumDistance 24, not 6: onChanged applies a live .offset() to the row the instant this gesture recognizes, and that layout shift broke a dot's tap on ~7pt of click jitter (see SpacePagerClickReliabilityTests); 24pt stays well short of mouseDragCommitThreshold (46).
    private var mouseDragGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onChanged { value in
                mouseDragOffset = value.translation.width
            }
            .onEnded { value in
                let translation = value.translation.width
                withOrbitAnimation(OrbitMotion.interactive) {
                    mouseDragOffset = 0
                }
                withOrbitAnimation(OrbitMotion.dramatic) {
                    _ = Self.commitMouseDrag(translation: translation, in: env)
                }
            }
    }

    // .all visibility, deliberately, matching SidebarDragSession.itemProvider(for:): narrowing risks the type not being advertised on the pasteboard, silently disabling drops.
    static func itemProvider(for payload: SpacePagerDragPayload) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = (try? JSONEncoder().encode(payload)) ?? Data()
        provider.registerDataRepresentation(for: .orbitSpacePagerPayload, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    @discardableResult
    static func commitMouseDrag(translation: CGFloat, in env: AppEnvironment) -> Bool {
        guard abs(translation) >= mouseDragCommitThreshold else { return false }
        if translation < 0 {
            env.nextSpace()
        } else {
            env.previousSpace()
        }
        return true
    }


    /// The symbol a Space is created with when nobody has picked an icon. Arc draws such a Space as a plain dot, so the switcher does too; a symbol the user chose explicitly (`iconKind` set) is kept.
    static let placeholderSymbol = "circle.grid.2x2"

    static func pagerIcon(for space: Space) -> SpaceIcon {
        if space.iconKind == nil, !space.iconIsEmoji, space.icon == placeholderSymbol {
            return .none
        }
        return space.resolvedIcon
    }

    static func sizeScale(forSpaceCount count: Int, availableWidth: CGFloat) -> CGFloat {
        guard count > 0, availableWidth > 0 else { return 1 }
        let fullSizeWidth = idealWidth(forSpaceCount: count, scale: 1)
        guard fullSizeWidth > availableWidth else { return 1 }
        let scaleThatWouldExactlyFit = availableWidth / fullSizeWidth
        return max(OrbitMetrics.spacePagerMinimumSizeScale, scaleThatWouldExactlyFit)
    }

    static func idealWidth(forSpaceCount count: Int, scale: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        let dotsWidth = CGFloat(count) * OrbitMetrics.spacePagerDotSize * scale
        let gapsWidth = CGFloat(max(0, count - 1)) * OrbitMetrics.spacePagerDotSpacing * scale
        let paddingWidth = OrbitMetrics.spacePagerContainerPadding * 2 * scale
        return dotsWidth + gapsWidth + paddingWidth
    }
}

private struct SpacePagerIconButton: View {
    var space: Space
    var theme: SpaceTheme
    var index: Int
    var activeIndex: Int?
    var sizeScale: CGFloat
    var isDropTarget: Bool

    @Environment(SpaceSwitchState.self) private var switching: SpaceSwitchState?

    private var highlightIntensity: Double {
        guard let activeIndex else { return 0 }
        guard let switching, switching.isDragging else { return index == activeIndex ? 1 : 0 }
        let livePosition = CGFloat(activeIndex) - switching.fraction
        return max(0, 1 - abs(livePosition - CGFloat(index)))
    }

    var body: some View {
        let highlight = highlightIntensity
        let side = OrbitMetrics.spacePagerDotSize * sizeScale
        let cornerRadius = OrbitMetrics.spacePagerTileCornerRadius * sizeScale
        SpaceIconView(
            icon: SpaceSwitcherPagerView.pagerIcon(for: space),
            size: side,
            foregroundColor: theme.readableForeground,
            dim: 1 - highlight,
            emojiScale: OrbitMetrics.spacePagerEmojiScaleFraction,
            symbolScale: OrbitMetrics.spacePagerSymbolScaleFraction,
            dotScale: OrbitMetrics.spacePagerDotScaleFraction,
            dimmedOpacity: OrbitMetrics.spacePagerIconInactiveOpacity,
            dimmedSaturation: OrbitMetrics.spacePagerIconInactiveSaturation
        )
        .frame(width: side, height: side)
        .background {
            // The active tile fades with `highlight`, so it follows a space swipe instead of snapping.
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(theme.readableForeground.opacity(OrbitMetrics.sidebarActiveRowOpacity * highlight))
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .orbitHoverHighlight(
            fill: theme.readableForeground.opacity(OrbitMetrics.sidebarHoverRowOpacity),
            cornerRadius: cornerRadius,
            isActive: highlight < 1
        )
        .scaleEffect(isDropTarget ? 1.12 : 1)
    }
}

struct SpacePagerDragPayload: Codable, Transferable, Equatable {
    var spaceID: SpaceID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .orbitSpacePagerPayload)
    }
}

extension UTType {
    static let orbitSpacePagerPayload = UTType(exportedAs: "com.orbit.browser.spacePagerPayload")
}
