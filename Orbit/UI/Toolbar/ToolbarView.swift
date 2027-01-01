// SwiftUI lets the more deeply nested view win overlapping gestures, so headerDoubleClickObserver never steals a click meant for a descendant control.

import AppKit
import SwiftUI
#if DEBUG
import OSLog
#endif

let trailingGlyphScale: CGFloat = 1.25
let siteControlGlyphScale: CGFloat = 0.92
let splitViewGlyphScale: CGFloat = 1.06
let splitCloseGlyphScale: CGFloat = 0.9

enum OrbitToolbarMetrics {
    static let height: CGFloat = 24

    static let topPadding: CGFloat = (height * 0.13).rounded()
    static let bottomPadding: CGFloat = (height * 0.13).rounded()
    static let totalHeight: CGFloat = topPadding + height + bottomPadding

    static let leadingPadding: CGFloat = 14
    static let trailingPadding: CGFloat = 18

    static let headerIconSize: CGFloat = 22

    static let navIconSize: CGFloat = headerIconSize
    static let navGlyphSize: CGFloat = 14
    static let navIconSpacing: CGFloat = 6
    static let trailingIconSpacing: CGFloat = 10

    static let trailingIconSize: CGFloat = headerIconSize
    static let trailingGlyphSize: CGFloat = (OrbitMetrics.trafficLightDiameter * trailingGlyphScale).rounded()

    static let siteControlGlyphSize: CGFloat = trailingGlyphSize * siteControlGlyphScale
    static let splitViewGlyphSize: CGFloat = trailingGlyphSize * splitViewGlyphScale
    static let splitCloseGlyphSize: CGFloat = trailingGlyphSize * splitCloseGlyphScale

    static let securityGlyphSize: CGFloat = 11

    // Applied to the address group itself, never conditionally to a child: ToolbarAddressCopyControl renders EmptyView() with no glyph, SwiftUI collapses that branch, and any padding attached to it collapses too.
    static let addressGroupHorizontalInset: CGFloat = 10

    // Fixed, not derived from glyph + padding: the leading control's glyph swaps between link/doc.on.doc/checkmark at different widths, and a padding-derived box would resize under the pointer and shove the domain text sideways mid-hover.
    static let addressCopyPillSize: CGFloat = headerIconSize

    static let addressPillGap: CGFloat = 2

    static let siteProfileNameMaxWidth: CGFloat = 96

    // Room the address row needs before the Site Profile dropdown joins it; below this the URL keeps the space and the profile stays reachable from the right-click menu.
    static let siteProfileDropdownMinimumAddressWidth: CGFloat = 200

    static func fitsSiteProfileDropdown(regionWidth: CGFloat, sideReserve: CGFloat) -> Bool {
        guard regionWidth.isFinite else { return true }
        return regionWidth - 2 * sideReserve >= siteProfileDropdownMinimumAddressWidth
    }

    static let navClusterWidth: CGFloat = navIconSize * 3 + navIconSpacing * 2
    static let trailingClusterWidth: CGFloat = trailingIconSize * 2 + trailingIconSpacing
    static let splitCloseClusterWidth: CGFloat = trailingIconSize + trailingIconSpacing

    static let openInOrbitClusterWidth: CGFloat = trailingIconSize + trailingIconSpacing

    static let addressSideReserve: CGFloat = addressSideReserve(withSidebarToggle: false)

    static let sidebarToggleClusterWidth: CGFloat = navIconSize + navIconSpacing

    // The width the address indicator is guaranteed to keep, however tight the pane gets; clampedAddressSideReserve(in:) gives up reserve rather than let the region shrink past this.
    static let minimumAddressWidth: CGFloat = trailingIconSize

    static func addressSideReserve(withSidebarToggle: Bool, withSplitClose: Bool = false, withOpenInOrbit: Bool = false) -> CGFloat {
        let leading = navClusterWidth + (withSidebarToggle ? sidebarToggleClusterWidth : 0)
        let trailing = trailingClusterWidth + (withSplitClose ? splitCloseClusterWidth : 0) + (withOpenInOrbit ? openInOrbitClusterWidth : 0)
        return max(leading, trailing)
    }

    static let contentDividerThickness: CGFloat = 1
    static let contentDividerOpacity: Double = 0.12


    static let hoverHighlightCornerRadius: CGFloat = 6

    static let hoverFillOpacityOnDarkHeader: Double = OrbitControlMetrics.controlHoverFillOpacityDark
    static let hoverFillOpacityOnLightHeader: Double = OrbitControlMetrics.controlHoverFillOpacityLight

    // Takes the already-decided glyph polarity rather than the background colour, so this cannot re-derive it by a different rule than the glyphs themselves were chosen by.
    static func hoverFillOpacity(glyphsAreDark: Bool) -> Double {
        glyphsAreDark ? hoverFillOpacityOnLightHeader : hoverFillOpacityOnDarkHeader
    }

    static let addressCopyCheckmarkLingerDuration: Double = 1.3
}

enum ToolbarSecurityGlyph {
    static func symbol(for security: SecurityLevel) -> String? {
        switch security {
        case .secure: "link"
        case .insecure, .mixedContent: "lock.slash"
        case .certificateError: "exclamationmark.triangle.fill"
        case .local, .unknown: nil
        }
    }

    static func isWarning(_ security: SecurityLevel) -> Bool {
        switch security {
        case .insecure, .mixedContent, .certificateError: true
        case .secure, .local, .unknown: false
        }
    }

    static func warningColor(for security: SecurityLevel) -> Color {
        security == .certificateError ? .red : .orange
    }
}

struct ToolbarTrailingGlyph: View {
    var symbol: String
    var glyphSize: CGFloat

    static let siteControl = ToolbarTrailingGlyph(
        symbol: "switch.2",
        glyphSize: OrbitToolbarMetrics.siteControlGlyphSize
    )
    static let splitView = ToolbarTrailingGlyph(
        symbol: "square.split.2x1",
        glyphSize: OrbitToolbarMetrics.splitViewGlyphSize
    )
    static let splitClose = ToolbarTrailingGlyph(
        symbol: "xmark",
        glyphSize: OrbitToolbarMetrics.splitCloseGlyphSize
    )
    static let openInOrbit = ToolbarTrailingGlyph(
        symbol: "arrow.up.forward.app",
        glyphSize: OrbitToolbarMetrics.trailingGlyphSize
    )

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: glyphSize, weight: .medium))
            .frame(width: OrbitToolbarMetrics.trailingIconSize, height: OrbitToolbarMetrics.trailingIconSize)
    }
}

// Three presets, not inferred flags: inferring split capability let a click create a SplitGroup with no container, stealing the main window's active tab via the shared processRoot; env.isSidebarVisible reflects only the main window's sidebar, so it can't gate a toggle elsewhere.
struct ToolbarPaneCapabilities: Equatable {
    var allowsSplit: Bool = true

    var allowsSidebarToggle: Bool = true

    var leadingInset: CGFloat = 0

    var showsOpenInOrbit: Bool = false

    static let full = ToolbarPaneCapabilities()

    static let singlePageWindow = ToolbarPaneCapabilities(allowsSplit: false, allowsSidebarToggle: false)

    static let littleOrbitWindow = ToolbarPaneCapabilities(
        allowsSplit: false,
        allowsSidebarToggle: false,
        leadingInset: OrbitMetrics.trafficLightLeadingInset + OrbitWindowControlMetrics.clusterWidth,
        showsOpenInOrbit: true
    )
}

struct ToolbarPalette: Equatable {
    var foreground: Color
    var dimmedForeground: Color
    var hoverFill: Color
}

@MainActor
struct ToolbarPageColors {
    let background: ThemeColor

    init(tab: Tab, in env: AppEnvironment, colorScheme: ColorScheme) {
        // Must never fall back to the Space's own theme: this bar's colour says something about the page, and a Space theme is the same colour on every tab in it, so it would dress a page-derived signal in a colour that isn't one.
        let neutral = colorScheme == .dark
            ? ThemeColor(red: 0.16, green: 0.155, blue: 0.18)
            : ThemeColor(red: 0.945, green: 0.945, blue: 0.955)
        background = Self.rawPageColor(tab: tab, in: env, colorScheme: colorScheme)?.composited(over: neutral) ?? neutral
    }

    // Resolution order: document surface colour, env.themeColors, PaneHeaderColorResolver's pulled colour, env.documentColors, the neutral; the document colour is first because env.themeColors is never cleared on navigation and would leave a stale pushed colour.
    private static func rawPageColor(tab: Tab, in env: AppEnvironment, colorScheme: ColorScheme) -> ThemeColor? {
        if OrbitInternalPageChrome.isDocumentPage(tab.url) {
            return OrbitInternalPageChrome.surfaceColor(
                for: OrbitInternalPageChrome.documentColorScheme(system: colorScheme)
            )
        }
        if let live = env.themeColors[tab.id] { return live }
        if let resolved = PaneHeaderColorResolver.shared.color(forTab: tab.id, url: tab.url) {
            return resolved
        }
        if let document = env.documentColors[tab.id] { return document }
        return PaneHeaderColorResolver.shared.documentColor(forTab: tab.id)
    }

    // Derived from the background itself, never system appearance: a dark page under a light appearance still needs light glyphs, and a mismatch is the near-black-on-near-black case PaneHeaderColorResolver guards against.
    var palette: ToolbarPalette {
        let foreground = Self.color(PaneHeaderColorResolver.foregroundColor(for: background))
        return ToolbarPalette(
            foreground: foreground,
            dimmedForeground: Self.color(PaneHeaderColorResolver.dimmedForegroundColor(for: background)),
            hoverFill: foreground.opacity(
                OrbitToolbarMetrics.hoverFillOpacity(
                    glyphsAreDark: PaneHeaderColorResolver.hasDarkForeground(on: background)
                )
            )
        )
    }

    static func color(_ theme: ThemeColor) -> Color {
        Color(.sRGB, red: theme.red, green: theme.green, blue: theme.blue, opacity: theme.alpha)
    }
}

struct ToolbarPageColorSampling: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var isEnabled = true
    var defersToContentCard = false

    private var contents: (any WebContents)? { env.webContents[tab.id] }

    private var samples: Bool {
        guard isEnabled else { return false }
        guard defersToContentCard, env.topTabStyle == .oneRow, env.activeTabID == tab.id else { return true }
        return env.splitGroup(for: tab.id) != nil
    }

    // isLoading matters because a reload keeps the same URL and engine; attached/detached matters because a pane can lay out before materializeWebContents registers its WebContents, so a .task that saw nil would never re-run.
    private var sampleTaskID: String {
        guard samples else { return "off" }
        let isLoading = env.navigationBox(for: tab.id)?.isLoading ?? false
        return "\(tab.id.uuidString)#\(tab.url.absoluteString)#\(contents == nil ? "detached" : "attached")#\(isLoading)"
    }

    func body(content: Content) -> some View {
        content.task(id: sampleTaskID) { await sampleHeaderColorIfNeeded() }
    }

    private func sampleHeaderColorIfNeeded() async {
        guard samples, env.themeColors[tab.id] == nil else { return }
        // Document pages resolve at rawPageColor's step 1 and never reach step 2; sampling their blank stray WebContents would cache a garbage colour that leaks into PageScrollerColorScheme via the shared resolver.
        guard !OrbitInternalPageChrome.isDocumentPage(tab.url) else { return }
        guard let contents else { return }
        await PaneHeaderColorResolver.shared.sample(tab: tab.id, url: tab.url, contents: contents)
    }
}

@MainActor
private struct ToolbarPane {
    let env: AppEnvironment
    let tab: Tab

    // Focuses this pane's split first: a Button captures its tap before it bubbles to SplitViewContainer's pane-level gesture, and several toolbar actions key off activeTabID rather than a tab id directly.
    func focusIfNeeded() {
        guard env.splitGroup(for: tab.id) != nil, env.activeTabID != tab.id else { return }
        env.focusSplitPane(index: tab.splitIndex)
    }

    func adoptMenuTheme() {
        OrbitMenuThemeSource.shared.adopt(environment: env, spaceID: tab.spaceID)
    }
}

struct ToolbarView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var tab: Tab

    var paneCapabilities: ToolbarPaneCapabilities = .full

    private var contents: (any WebContents)? {
        env.webContents[tab.id]
    }

    private var pageColors: ToolbarPageColors {
        ToolbarPageColors(tab: tab, in: env, colorScheme: colorScheme)
    }

    private var headerBackground: ThemeColor { pageColors.background }

    var body: some View {
        let colors = pageColors
        let headerBackground = colors.background
        let palette = colors.palette
        VStack(spacing: 0) {
            Spacer(minLength: 0).frame(height: OrbitToolbarMetrics.topPadding)

            ZStack {
                if showsTabCount {
                    tabIndexRow(palette)
                } else {
                    // Full row first; when it cannot fit the pane the secondary trailing buttons fold into an overflow menu.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            navigationCluster(palette)
                            // minLength: 0, not positive: a nonzero minimum inflates the header's minimum width and overflows narrow split panes, sliding the cluster row past the rounded edges.
                            Spacer(minLength: 0)
                            trailingCluster(palette)
                        }
                        HStack(spacing: 0) {
                            navigationCluster(palette)
                            Spacer(minLength: 0)
                            compactTrailingCluster(palette)
                        }
                    }

                    centredAddressRegion(palette)
                }
            }
            .padding(.leading, (showsTabCount ? OrbitToolbarMetrics.tabIndexLeadingPadding : OrbitToolbarMetrics.leadingPadding) + paneCapabilities.leadingInset)
            .padding(.trailing, OrbitToolbarMetrics.trailingPadding)
            .frame(height: OrbitToolbarMetrics.height)

            Spacer(minLength: 0).frame(height: OrbitToolbarMetrics.bottomPadding)
        }
        .frame(height: OrbitToolbarMetrics.totalHeight)
        .frame(maxWidth: .infinity)
        .background(ToolbarPageColors.color(headerBackground))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.foreground.opacity(OrbitToolbarMetrics.contentDividerOpacity))
                .frame(height: OrbitToolbarMetrics.contentDividerThickness)
                .allowsHitTesting(false)
        }
        .toolbarPageContextMenu(tab: tab)
        .background(headerDoubleClickObserver)
        .animation(
            OrbitThemeMotion.animation(reduceMotion: reduceMotion, token: OrbitMotion.fade),
            value: headerBackground
        )
        .modifier(ToolbarPageColorSampling(tab: tab))
        #if DEBUG
        .background(frameProbe)
        .background(colourProbe)
        .background(hitTestProbe)
        #endif
    }

    private var showsSidebarToggle: Bool {
        // the one row has this button itself, right above the panes
        paneCapabilities.allowsSidebarToggle && !env.isSidebarVisible && tab.splitIndex == 0 && env.topTabStyle != .oneRow
    }

    private var showsTabCount: Bool { showsSidebarToggle && env.topTabStyle == .tabIndex }

    private var showsSplitClose: Bool {
        paneCapabilities.allowsSplit && SplitPaneCloseControl.isApplicable(to: tab, in: env)
    }

    private func navigationCluster(_ palette: ToolbarPalette) -> some View {
        HStack(spacing: OrbitToolbarMetrics.navIconSpacing) {
            if showsSidebarToggle {
                ToolbarSidebarButton(palette: palette)
            }
            pageNavigation(palette)
        }
    }

    @ViewBuilder
    private func pageNavigation(_ palette: ToolbarPalette) -> some View {
        ToolbarHistoryButton(tab: tab, direction: .back, palette: palette)
        ToolbarHistoryButton(tab: tab, direction: .forward, palette: palette)
        ToolbarPageReloadButton(tab: tab, palette: palette)
    }

    private func tabIndexRow(_ palette: ToolbarPalette) -> some View {
        GeometryReader { proxy in
            let count = env.topTabCount
            let content = ToolbarTabIndexFit.Content(count: count, showsSplitClose: showsSplitClose, in: env)
            let fit = ToolbarTabIndexFit(width: proxy.size.width, content: content)
            ToolbarTabIndexRow {
                ToolbarTabIndexControls(fit: fit, content: content, count: count, palette: palette) { pageNavigation(palette) }
                if fit.showsAddress {
                    ToolbarAddress(
                        tab: tab,
                        palette: palette,
                        showsSiteProfile: fit.addressWidth >= OrbitToolbarMetrics.siteProfileDropdownMinimumAddressWidth
                    )
                }
                if fit.showsAllTrailing {
                    trailingCluster(palette)
                } else {
                    compactTrailingCluster(palette, holdsNavigation: !fit.showsNavigation)
                }
            }
        }
    }

    private func centredAddressRegion(_ palette: ToolbarPalette) -> some View {
        GeometryReader { proxy in
            let reserve = clampedAddressSideReserve(in: proxy.size.width)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ToolbarAddress(
                    tab: tab,
                    palette: palette,
                    showsSiteProfile: OrbitToolbarMetrics.fitsSiteProfileDropdown(regionWidth: proxy.size.width, sideReserve: reserve)
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, reserve)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func clampedAddressSideReserve(in width: CGFloat) -> CGFloat {
        let desired = OrbitToolbarMetrics.addressSideReserve(
            withSidebarToggle: showsSidebarToggle,
            withSplitClose: showsSplitClose,
            withOpenInOrbit: paneCapabilities.showsOpenInOrbit
        )
        guard width.isFinite, width > 0 else { return desired }
        return min(desired, max(0, (width - OrbitToolbarMetrics.minimumAddressWidth) / 2))
    }

    private func compactTrailingCluster(_ palette: ToolbarPalette, holdsNavigation: Bool = false) -> some View {
        HStack(spacing: OrbitToolbarMetrics.trailingIconSpacing) {
            ToolbarSiteControlButton(tab: tab, palette: palette)
            if paneCapabilities.allowsSplit || paneCapabilities.showsOpenInOrbit {
                ToolbarOverflowButton(tab: tab, paneCapabilities: paneCapabilities, holdsNavigation: holdsNavigation, palette: palette)
            }
        }
    }

    private func trailingCluster(_ palette: ToolbarPalette) -> some View {
        HStack(spacing: OrbitToolbarMetrics.trailingIconSpacing) {
            ToolbarSiteControlButton(tab: tab, palette: palette)
            if paneCapabilities.allowsSplit {
                ToolbarSplitButton(tab: tab, palette: palette)
                SplitPaneCloseControl(tab: tab, foreground: palette.foreground)
            }
            if paneCapabilities.showsOpenInOrbit {
                ToolbarGlyphButton(glyph: .openInOrbit, palette: palette) {
                    env.perform(.openIntoMainWindow)
                }
                .orbitTooltip("Open in Orbit (\u{2318}O)")
            }
        }
    }

    #if DEBUG
    private static let selfCheckLogger = Logger(subsystem: "com.orbit.browser", category: "ToolbarSelfCheck")

    private var frameProbe: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { logSelfCheck(frame: proxy.frame(in: .global), label: "appear") }
                .onChange(of: proxy.frame(in: .global)) { _, newFrame in
                    logSelfCheck(frame: newFrame, label: "change")
                }
        }
    }

    // Gated on DiagnosticChannel.toolbarColour (ORBIT_LOG_TOOLBAR_COLOUR=1), not just #if DEBUG: OrbitDemo is itself a DEBUG build and would otherwise log every navigation.
    private var colourProbe: some View {
        Color.clear.onChange(of: headerBackground, initial: true) { _, background in
            guard DiagnosticChannel.toolbarColour.isEnabled else { return }
            ToolbarView.selfCheckLogger.info("""
            [colour] url=\(self.tab.url.absoluteString, privacy: .public) \
            declared=\(String(describing: self.env.themeColors[self.tab.id]), privacy: .public) \
            live=\(String(describing: PaneHeaderColorResolver.shared.color(forTab: self.tab.id, url: self.tab.url)), privacy: .public) \
            hint=\(String(describing: PaneHeaderColorResolver.shared.cachedColor(for: self.tab.url)), privacy: .public) \
            contents=\(self.contents == nil ? "none" : "attached", privacy: .public) \
            painted=\(String(describing: background), privacy: .public) \
            glyphs=\(String(describing: PaneHeaderColorResolver.foreground(for: background)), privacy: .public)
            """)
        }
    }

    private var hitTestProbe: some View {
        HeaderHitTestProbe(tabID: tab.id)
    }

    private func logSelfCheck(frame: CGRect, label: String) {
        guard DiagnosticChannel.toolbarFrame.isEnabled else { return }
        ToolbarView.selfCheckLogger.info(
            "[\(label, privacy: .public)] tab=\(self.tab.id.uuidString, privacy: .public) toolbar frame=\(String(describing: frame), privacy: .public)"
        )
    }
    #endif


    private var headerDoubleClickObserver: some View {
        HeaderDoubleClickObserver(
            onDoubleClick: { OrbitTitleBarDoubleClick.handle(on: NSApp.keyWindow) },
            // a Little Orbit window has no switcher of its own, only the main window's environment
            ignores: { paneCapabilities.allowsSidebarToggle && env.topTabs.covers($0) }
        )
    }
}

struct ToolbarSidebarButton: View {
    @Environment(AppEnvironment.self) private var env
    var palette: ToolbarPalette
    var glyphSize = OrbitToolbarMetrics.navGlyphSize

    // Never focuses a pane: this acts on window-wide sidebar state, not on one pane's tab.
    var body: some View {
        ToolbarSymbolButton(symbol: "sidebar.left", palette: palette, glyphSize: glyphSize) { env.perform(.toggleSidebar) }
            .orbitTooltip("Show/Hide Sidebar (\u{2318}S)")
    }
}

struct ToolbarHistoryButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var direction: ToolbarNavDirection
    var palette: ToolbarPalette

    private var contents: (any WebContents)? { env.webContents[tab.id] }

    // Reads tab.id's mirror, never env.activeTabID's, so a two-pane split can show back enabled in one pane and disabled in the other. One field rather than a whole NavigationState, so a progress tick or title change does not re-run this body.
    private var isEnabled: Bool {
        let navigation = env.navigationBox(for: tab.id)
        return (direction == .back ? navigation?.canGoBack : navigation?.canGoForward) ?? false
    }

    var body: some View {
        ToolbarNavButton(
            symbol: direction == .back ? "chevron.left" : "chevron.right",
            direction: direction,
            isEnabled: isEnabled,
            foreground: palette.foreground,
            dimmedForeground: palette.dimmedForeground,
            history: { contents?.sessionHistory() ?? [] },
            onNavigate: {
                ToolbarPane(env: env, tab: tab).focusIfNeeded()
                if direction == .back { contents?.goBack() } else { contents?.goForward() }
            },
            onNavigateInNewTab: { url in
                guard let spaceID = env.tab(tab.id)?.spaceID ?? env.activeSpace?.id else { return }
                _ = env.openTab(url: url, in: spaceID)
            },
            onSelectHistory: { offset in
                ToolbarPane(env: env, tab: tab).focusIfNeeded()
                contents?.go(offset: offset)
            }
        )
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius,
            isActive: isEnabled
        )
    }
}

struct ToolbarPageReloadButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var palette: ToolbarPalette

    private var isLoading: Bool { env.navigationBox(for: tab.id)?.isLoading ?? false }

    var body: some View {
        ToolbarReloadButton(isLoading: isLoading, foreground: palette.foreground, hoverFill: palette.hoverFill) {
            ToolbarPane(env: env, tab: tab).focusIfNeeded()
            if isLoading { env.webContents[tab.id]?.stopLoading() } else { env.reloadTab(tab.id, ignoringCache: false) }
        }
    }
}

struct ToolbarAddress: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var palette: ToolbarPalette
    var showsSiteProfile = false
    var font = OrbitFont.addressIndicator
    var textOpacity = 0.85
    var textInset = OrbitToolbarMetrics.addressGroupHorizontalInset

    @State private var toolbarSettings = ToolbarSettings.shared
    @State private var developerModeSettings = DeveloperModeSettings.shared

    private var security: SecurityLevel {
        env.navigationBox(for: tab.id)?.security ?? NavigationState.empty.security
    }

    // OR'd with developerModeSettings.isEnabled: Arc also forces the full URL on in Developer Mode, a second and independent reason from toolbarSettings.showsFullURL, and neither flag may be folded into the other.
    private var addressText: String? {
        ToolbarAddressText.text(
            for: tab.url,
            showsFullURL: toolbarSettings.showsFullURL || developerModeSettings.isEnabled
        )
    }

    // Explicit exclusion of document pages here, not left to fall out of SecurityLevel's .local/.unknown-to-no-glyph rule: a future change to that rule must not silently make the copy control reachable on an orbit://note/<uuid> URL.
    private var isWebAddress: Bool {
        addressText != nil && !OrbitInternalPageChrome.isDocumentPage(tab.url)
    }

    private var hasSecurityGlyph: Bool {
        ToolbarSecurityGlyph.symbol(for: security) != nil
    }

    var body: some View {
        HStack(spacing: 0) {
            if isWebAddress {
                leadingControl
            }
            field
            if showsSiteProfile, isWebAddress, env.store.siteProfileDropdownSiteKey(forTab: tab.id) != nil {
                ToolbarSiteProfileButton(tab: tab, palette: palette)
            }
        }
    }

    private var leadingControl: some View {
        ToolbarAddressCopyControl(
            security: security,
            url: tab.url,
            foreground: palette.foreground
        )
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius,
            isActive: hasSecurityGlyph
        )
        .padding(.trailing, hasSecurityGlyph ? OrbitToolbarMetrics.addressPillGap : 0)
    }

    private var field: some View {
        OrbitNSActionButton {
            ToolbarPane(env: env, tab: tab).focusIfNeeded()
            // Document pages route to .blankPane(tab.id), not .editURL(tab.url), so orbit://note/<uuid> is never shown for editing; blankPaneMode(for:) is the one decision this click and Cmd+L share.
            env.perform(.addressBarCommandBar)
        } label: {
            Text(addressText ?? ToolbarAddressText.placeholder)
                .font(font)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(palette.foreground.opacity(addressText == nil ? 0.45 : textOpacity))
                .padding(.horizontal, textInset)
                .frame(height: OrbitToolbarMetrics.addressCopyPillSize)
                .contentShape(Rectangle())
        }
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius
        )
        .orbitTooltip("Search or Enter URL (\u{2318}L)")
    }
}

struct ToolbarSiteProfileButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var palette: ToolbarPalette

    var body: some View {
        let name = env.store.boundSiteProfile(forTab: tab.id)?.name
            ?? env.store.siteProfileDropdownSiteKey(forTab: tab.id).map { env.store.defaultSiteProfileName(forSiteKey: $0) }
            ?? SiteProfile.defaultName
        OrbitMenuButton(entries: {
            ToolbarPane(env: env, tab: tab).focusIfNeeded()
            ToolbarPane(env: env, tab: tab).adoptMenuTheme()
            return ToolbarContextMenu.siteProfileDropdownEntries(forTab: tab.id, in: env)
        }) {
            HStack(spacing: 4) {
                Text(name)
                    .font(OrbitFont.addressIndicator)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: OrbitToolbarMetrics.siteProfileNameMaxWidth, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(palette.foreground.opacity(0.85))
            .padding(.horizontal, 8)
            .frame(height: OrbitToolbarMetrics.addressCopyPillSize)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius
        )
        .layoutPriority(1)
        .padding(.leading, OrbitToolbarMetrics.addressPillGap)
        .orbitTooltip("Site Profile: \(name)")
        .accessibilityLabel("Site Profile: \(name)")
    }
}

struct ToolbarSiteControlButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var palette: ToolbarPalette
    var glyph = ToolbarTrailingGlyph.siteControl

    private var spaceTheme: SpaceTheme? {
        env.space(tab.spaceID)?.theme ?? env.activeSpace?.theme
    }

    // Keyed by tab id, not a bare Bool, since a Bool can't say which pane's popover is open; the setter only clears the id when it is still this pane's own, so two panes can't race.
    private var siteControlPopoverBinding: Binding<Bool> {
        Binding(
            get: { env.siteControlPresentedTabID == tab.id },
            set: { isPresented in
                if isPresented {
                    env.siteControlPresentedTabID = tab.id
                } else if env.siteControlPresentedTabID == tab.id {
                    env.siteControlPresentedTabID = nil
                }
            }
        )
    }

    var body: some View {
        ToolbarGlyphButton(glyph: glyph, palette: palette) {
            ToolbarPane(env: env, tab: tab).focusIfNeeded()
            env.siteControlPresentedTabID = tab.id
        }
        .popover(isPresented: siteControlPopoverBinding, arrowEdge: .bottom) {
            SiteControlPopoverView(tab: tab)
                .environment(\.orbitSpaceTheme, spaceTheme)
        }
    }
}

struct ToolbarSplitButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var palette: ToolbarPalette
    var glyph = ToolbarTrailingGlyph.splitView

    var body: some View {
        OrbitMenuButton(entries: {
            ToolbarPane(env: env, tab: tab).adoptMenuTheme()
            return SplitLayoutOption.menuEntries(forPaneOf: tab, in: env)
        }) {
            glyph.foregroundStyle(palette.foreground)
        }
        .frame(width: OrbitToolbarMetrics.trailingIconSize, height: OrbitToolbarMetrics.trailingIconSize)
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius
        )
        .orbitTooltip("Split View Options")
    }
}

/// Narrow fallback: the split, close-pane and open-in-Orbit buttons, and page navigation where even that has no room, fold into one overflow menu so the cluster never collides with the navigation cluster or the address.
struct ToolbarOverflowButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var paneCapabilities: ToolbarPaneCapabilities = .full
    var holdsNavigation = false
    var palette: ToolbarPalette

    var body: some View {
        OrbitMenuButton(entries: overflowEntries) {
            ToolbarTrailingGlyph(symbol: "ellipsis", glyphSize: OrbitToolbarMetrics.trailingGlyphSize)
                .foregroundStyle(palette.foreground)
        }
        .frame(width: OrbitToolbarMetrics.trailingIconSize, height: OrbitToolbarMetrics.trailingIconSize)
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius
        )
        .orbitTooltip("More")
        .accessibilityLabel("More")
    }

    private func overflowEntries() -> [OrbitContextMenuEntry] {
        ToolbarPane(env: env, tab: tab).adoptMenuTheme()
        var entries: [OrbitContextMenuEntry] = holdsNavigation ? navigationEntries() + [.divider()] : []
        if paneCapabilities.allowsSplit {
            entries += SplitLayoutOption.menuEntries(forPaneOf: tab, in: env)
            if SplitPaneCloseControl.isApplicable(to: tab, in: env) {
                entries.append(.divider())
                entries.append(.item(OrbitContextMenuItem(title: "Close This Pane", systemImage: "xmark") {
                    env.closeSplitPane(tab.id)
                }))
            }
        }
        if paneCapabilities.showsOpenInOrbit {
            if !entries.isEmpty { entries.append(.divider()) }
            entries.append(.item(OrbitContextMenuItem(title: "Open in Orbit", systemImage: "arrow.up.forward.app", shortcut: "\u{2318}O") {
                env.perform(.openIntoMainWindow)
            }))
        }
        return entries
    }
}

private extension ToolbarOverflowButton {
    func navigationEntries() -> [OrbitContextMenuEntry] {
        let navigation = env.navigationBox(for: tab.id)
        let contents = env.webContents[tab.id]
        let isLoading = navigation?.isLoading ?? false
        func item(_ title: String, _ symbol: String, isEnabled: Bool = true, _ action: @escaping () -> Void) -> OrbitContextMenuEntry {
            .item(OrbitContextMenuItem(title: title, systemImage: symbol, isEnabled: isEnabled) {
                ToolbarPane(env: env, tab: tab).focusIfNeeded()
                action()
            })
        }
        return [
            item("Back", "chevron.left", isEnabled: navigation?.canGoBack ?? false) { contents?.goBack() },
            item("Forward", "chevron.right", isEnabled: navigation?.canGoForward ?? false) { contents?.goForward() },
            item(isLoading ? "Stop" : "Reload", isLoading ? "xmark" : "arrow.clockwise") {
                if isLoading { contents?.stopLoading() } else { env.reloadTab(tab.id, ignoringCache: false) }
            },
        ]
    }
}

private struct ToolbarSymbolButton: View {
    var symbol: String
    var palette: ToolbarPalette
    var glyphSize = OrbitToolbarMetrics.navGlyphSize
    var action: () -> Void

    var body: some View {
        OrbitNSActionButton(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glyphSize, weight: .medium))
                .frame(width: OrbitToolbarMetrics.navIconSize, height: OrbitToolbarMetrics.navIconSize)
        }
        .foregroundStyle(palette.foreground)
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius
        )
    }
}

private struct ToolbarGlyphButton: View {
    var glyph: ToolbarTrailingGlyph
    var palette: ToolbarPalette
    var action: () -> Void

    var body: some View {
        OrbitNSActionButton(action: action) {
            glyph.foregroundStyle(palette.foreground)
        }
        .orbitHoverHighlight(
            fill: palette.hoverFill,
            cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius
        )
    }
}

private struct ToolbarPageContextMenuModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    @State private var toolbarSettings = ToolbarSettings.shared
    @State private var developerModeSettings = DeveloperModeSettings.shared

    func body(content: Content) -> some View {
        content.orbitRightClickMenu { () -> [OrbitContextMenuEntry] in
            ToolbarPane(env: env, tab: tab).adoptMenuTheme()
            return ToolbarContextMenu(tab: tab, settings: toolbarSettings, developerModeSettings: developerModeSettings).entries(in: env)
        }
    }
}

extension View {
    func toolbarPageContextMenu(tab: Tab) -> some View {
        modifier(ToolbarPageContextMenuModifier(tab: tab))
    }
}

#if DEBUG
// Mounted as a .background(), so its own NSView is laid out at exactly the header's frame.
private struct HeaderHitTestProbe: NSViewRepresentable {
    var tabID: TabID

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.tabID = tabID
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.tabID = tabID
    }

    final class ProbeView: NSView {
        var tabID: TabID?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // stdout is block-buffered when output is redirected to a file, which is exactly how this probe gets read, so print(_:) would sit unflushed until the app quit.
        private func emit(_ line: String) {
            FileHandle.standardError.write(Data((line + "\n").utf8))
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orbit-hit-test-probe.log")
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data((line + "\n").utf8))
                try? handle.close()
            } else {
                try? Data((line + "\n").utf8).write(to: url)
            }
        }

        private func dumpTree(_ view: NSView, depth: Int) {
            let indent = String(repeating: "  ", count: depth)
            emit("[TREE] \(indent)\(type(of: view)) windowFrame=\(view.convert(view.bounds, to: nil)) hidden=\(view.isHidden) alpha=\(view.alphaValue) dragWindow=\(view.mouseDownCanMoveWindow)")
            for subview in view.subviews { dumpTree(subview, depth: depth + 1) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // Deferred: SwiftUI is still mid-layout when this fires, so sibling controls' NSViews may not be positioned yet.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.probe()
            }
        }

        private func firstHostingView(from view: NSView) -> NSView? {
            var node: NSView? = view.superview
            while let current = node {
                if "\(type(of: current))".hasPrefix("NSHostingView") { return current }
                node = current.superview
            }
            return nil
        }

        private func probe() {
            guard DiagnosticChannel.toolbarHitTest.isEnabled else { return }
            guard let window, let contentView = window.contentView else { return }
            // Started where AppKit starts it: NSWindow.sendEvent(_:) hit-tests from the theme frame, not the content view.
            let themeFrame = contentView.superview ?? contentView
            let band = OrbitToolbarMetrics.topPadding + OrbitToolbarMetrics.height / 2
            let step = OrbitToolbarMetrics.navIconSize + OrbitToolbarMetrics.navIconSpacing
            var points: [(String, NSPoint)] = []
            for (index, name) in ["nav0", "nav1", "nav2", "nav3"].enumerated() {
                let x = OrbitToolbarMetrics.leadingPadding + OrbitToolbarMetrics.navIconSize / 2 + step * CGFloat(index)
                points.append((name, NSPoint(x: x, y: band)))
            }
            points.append(("address", NSPoint(x: bounds.midX, y: band)))
            points.append(("bare-chrome", NSPoint(x: bounds.maxX - 120, y: band)))

            emit("[HIT-TEST PROBE] tab=\(tabID?.uuidString.prefix(8) ?? "?") headerFrameInWindow=\(convert(bounds, to: nil)) windowContentLayoutRect=\(window.contentLayoutRect) windowFrame=\(window.frame)")
            for (name, pointInSelf) in points {
                // Converted through the window, not assumed: this view is flipped (SwiftUI-hosted) and the window is not.
                let pointInWindow = convert(pointInSelf, to: nil)
                var chain: [String] = []
                var node = themeFrame.hitTest(pointInWindow)
                while let current = node {
                    chain.append("\(type(of: current))[dragWindow=\(current.mouseDownCanMoveWindow)]")
                    node = current.superview
                }
                emit("[HIT-TEST PROBE]   \(name) atWindow=\(pointInWindow) -> \(chain.isEmpty ? "NOTHING" : chain.joined(separator: " < "))")
            }
            guard DiagnosticChannel.toolbarViewTree.isEnabled else { return }

            if let first = points.first {
                let pointInWindow = convert(first.1, to: nil)
                if let hosting = firstHostingView(from: self) {
                    let pointInHosting = hosting.convert(pointInWindow, from: nil)
                    emit("[SIBLINGS] hosting=\(type(of: hosting)) point=\(pointInWindow) inHosting=\(pointInHosting) subviews=\(hosting.subviews.count)")
                    for (index, subview) in hosting.subviews.enumerated().reversed() {
                        let contains = subview.frame.contains(pointInHosting)
                        let resolved = subview.hitTest(pointInHosting)
                        emit("[SIBLINGS]   [\(index)] \(type(of: subview)) frame=\(subview.frame) containsPoint=\(contains) hitTest=\(resolved.map { "\(type(of: $0))" } ?? "nil")")
                    }
                }
            }
            dumpTree(themeFrame, depth: 0)
        }
    }
}
#endif

private struct HeaderDoubleClickObserver: NSViewRepresentable {
    var onDoubleClick: () -> Void
    var ignores: (NSEvent) -> Bool

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onDoubleClick = onDoubleClick
        view.ignores = ignores
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        nsView.ignores = ignores
    }

    final class ObserverView: NSView {
        var onDoubleClick: (() -> Void)?
        var ignores: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, event.clickCount == 2, let window = self.window, event.window === window else { return event }
                let locationInView = self.convert(event.locationInWindow, from: nil)
                if self.bounds.contains(locationInView), self.ignores?(event) != true {
                    self.onDoubleClick?()
                }
                // Never consumed.
                return event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { removeMonitor() }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
