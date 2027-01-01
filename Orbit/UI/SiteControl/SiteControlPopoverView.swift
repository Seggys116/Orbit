import AppKit
import SwiftUI

struct SiteControlPopoverView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.orbitSpaceTheme) private var spaceTheme

    // Every property and method below reads tab/tab.id, never env.activeTab: that would describe whichever pane is focused rather than the pane whose button was actually pressed (wrong in a split, wrong for a Little Orbit window).
    var tab: Tab

    @State private var developerModeEnabled = DeveloperModeSettings.isEnabled
    @State private var isAutoPeekEnabled = SiteControlPopoverView.isOpenLinksInModalEnabled
    @State private var boostsEditorSheet: BoostsEditorSheet?
    // EngineSession is not @Observable, so a write through it would not invalidate the view; caching here and reloading explicitly avoids a stale row until reopened.
    @State private var permissionRows: [PermissionRow] = []
    @State private var extensionActionEntries: [ExtensionActionEntry] = []
    // One slot for both action and options popovers together — opening either kind for any extension must close whatever the other one currently holds, or they stack.
    @State private var openExtensionPopup: OpenExtensionPopup?
    @State private var activeExtensionPopupModel: ExtensionActionPopupModel?
    @State private var cookiesClearState: ClearActionState = .idle
    @State private var cacheClearState: ClearActionState = .idle
    @State private var certificateDetailSheet: SiteCertificateDetailSheet?
    @State private var darkModeRevision = 0

    #if DEBUG
    // ImageRenderer cannot flatten an NSViewRepresentable click-catcher and paints a saturated yellow block instead; suppressed only during screenshot generation.
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    private var host: String { tab.url.host() ?? "This site" }

    // Read fresh on every access, never cached: WebContents.currentCertificate() has no change notification.
    private var certificate: SiteCertificate? {
        env.webContents[tab.id]?.currentCertificate()
    }

    private var chrome: SpaceThemeChrome? {
        spaceTheme.map { SpaceThemeChrome(theme: $0, colorScheme: colorScheme) }
    }

    private var secondaryText: AnyShapeStyle {
        chrome.map { AnyShapeStyle($0.secondaryForeground) } ?? AnyShapeStyle(HierarchicalShapeStyle.secondary)
    }

    private var pressStyle: OrbitPressReportingButtonStyle {
        OrbitPressReportingButtonStyle(dimsOnPress: chrome == nil)
    }

    @ViewBuilder
    private var sectionDivider: some View {
        if let chrome {
            Rectangle()
                .fill(chrome.divider)
                .frame(height: OrbitMetrics.contextMenuDividerThickness)
        } else {
            Divider()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            sectionDivider
            actionIconRow
            if Self.isExtensionsSectionVisible(engine: env.engine) {
                sectionDivider
                extensionsRow
            }
            sectionDivider
            settingsSection
            sectionDivider
            secureFooter
        }
        .frame(width: 300)
        .orbitThemedSurface(chrome)
        .orbitThemeAnimation(value: chrome)
        .onAppear {
            reloadPermissionRows()
            reloadExtensionActionEntries()
            openPendingExtensionActionIfRequested()
        }
        .onChange(of: env.pendingExtensionActionID) { _, _ in
            openPendingExtensionActionIfRequested()
        }
        .onReceive(NotificationCenter.default.publisher(for: SiteDarkModeStore.didChangeNotification)) { _ in
            darkModeRevision += 1
        }
        .onDisappear {
            closeExtensionPopup()
        }
        .sheet(item: $boostsEditorSheet) { sheet in
            // .environment(env) here is load-bearing: this popover is an NSPopover, and a .sheet it opens is a separate SwiftUI hosting context that does not automatically inherit @Environment(AppEnvironment.self) — its absence was a real crash.
            DismissableSheetChrome {
                sheet.view
                    .environment(env)
            }
        }
        .sheet(item: $certificateDetailSheet) { sheet in
            DismissableSheetChrome {
                SiteCertificateDetailView(certificate: sheet.certificate, host: sheet.host)
            }
        }
    }

    // Explicit .keyboardShortcut(.cancelAction) (Escape): a .sheet presented from a view inside a .popover is not guaranteed to honour Escape on its own.
    private struct DismissableSheetChrome<Content: View>: View {
        @Environment(\.dismiss) private var dismiss
        @ViewBuilder var content: () -> Content

        var body: some View {
            ZStack(alignment: .topTrailing) {
                content()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .padding(10)
                .accessibilityLabel("Close")
            }
        }
    }

    struct BoostsEditorSheet: Identifiable {
        let id = UUID()
        let view: AnyView
    }

    struct SiteCertificateDetailSheet: Identifiable {
        let id = UUID()
        let certificate: SiteCertificate
        let host: String
    }

    static func makeBoostsEditorSheet(for host: String, extensionPoints: UIExtensionPoints) -> BoostsEditorSheet? {
        guard let view = extensionPoints.boostsEditor?(host) else { return nil }
        return BoostsEditorSheet(view: view)
    }

    static var isOpenLinksInModalEnabled: Bool {
        PeekSettings.isAutomaticPeekEnabled
    }

    static func setOpenLinksInModal(_ enabled: Bool) {
        PeekSettings.isAutomaticPeekEnabled = enabled
    }

    private var header: some View {
        HStack(spacing: 10) {
            lockGlyph
            VStack(alignment: .leading, spacing: 2) {
                Text(host)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(securityLabel).font(.system(size: 11)).foregroundStyle(secondaryText)
            }
            Spacer()
        }
        .padding(.horizontal, OrbitMetrics.siteControlRowHorizontalMargin)
        .padding(.vertical, 14)
    }

    // nil, not EmptyView, for .local/.unknown: drawing nothing means the enclosing HStack loses its gap for that child, an accepted consequence rather than a sizing bug.
    private var securitySymbol: String? {
        switch env.webContents[tab.id]?.navigationState.security {
        case .secure: return "lock.fill"
        case .certificateError: return "lock.trianglebadge.exclamationmark.fill"
        case .insecure, .mixedContent: return "lock.slash"
        case .local, .unknown, nil: return nil
        }
    }

    // Exhaustive over SecurityLevel, not default:, so a new case is a compile error here rather than a silently swallowed one.
    private var securityColor: Color {
        switch env.webContents[tab.id]?.navigationState.security {
        case .secure: return .green
        case .certificateError: return .red
        case .insecure, .mixedContent: return .orange
        case .local, .unknown, nil: return chrome?.secondaryForeground ?? .secondary
        }
    }

    private var securityLabel: String {
        switch env.webContents[tab.id]?.navigationState.security {
        case .secure: return "Connection is secure"
        case .certificateError: return "Certificate problem"
        case .insecure: return "Not secure"
        case .mixedContent: return "Partially secure"
        case .local: return "Local page"
        case .unknown, nil: return "Unknown"
        }
    }

    @ViewBuilder
    private var lockGlyph: some View {
        if let symbol = securitySymbol {
            if let certificate {
                Button {
                    certificateDetailSheet = SiteCertificateDetailSheet(certificate: certificate, host: host)
                } label: {
                    Image(systemName: symbol)
                        .foregroundStyle(securityColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View certificate for \(host)")
            } else {
                Image(systemName: symbol)
                    .foregroundStyle(securityColor)
            }
        }
    }


    // The same lookup CaptureController.present(tabID:fullPage:env:) performs, so this gate and that guard cannot disagree about what counts as "live".
    private var hasLiveContentsForActionRow: Bool {
        env.webContents[tab.id] != nil
    }

    private var readerIsPresented: Bool {
        ReaderCoordinator.shared.session(for: tab.id)?.isPresented == true
    }

    private var readingAloud: Bool {
        ReaderCoordinator.shared.session(for: tab.id)?.isReadingAloud == true
    }

    private var darkModeHostKey: String? { SiteDarkModeStore.hostKey(for: tab.url) }

    // the store posts a notification rather than being observable, so a revision counter makes the row follow it.
    private var isDarkModeOn: Bool {
        _ = darkModeRevision
        return SiteDarkModeRuntime.isActive(for: tab.url, privateSession: isPrivateSession)
    }

    private var isPrivateSession: Bool {
        env.webContents[tab.id].map { !$0.session.isPersistent } ?? false
    }

    private var actionIconRow: some View {
        HStack(spacing: OrbitMetrics.siteControlActionButtonGap) {
            shareIconButton
            iconActionButton(
                symbol: "bolt.circle",
                accessibilityLabel: "Boosts: \(activeBoostsSubtitle)",
                disabled: !hasLiveContentsForActionRow,
                unavailableReason: "No page is open to attach a Boost to."
            ) {
                boostsEditorSheet = Self.makeBoostsEditorSheet(for: host, extensionPoints: env.extensionPoints)
            }
            iconActionButton(
                symbol: "camera.viewfinder",
                accessibilityLabel: "Capture Page",
                disabled: !hasLiveContentsForActionRow,
                unavailableReason: "No page is open to capture."
            ) {
                env.extensionPoints.presentCaptureTool?(tab.id, false)
            }
            iconActionButton(
                symbol: "doc.on.doc",
                accessibilityLabel: "Capture Full Page",
                disabled: !hasLiveContentsForActionRow,
                unavailableReason: "No page is open to capture."
            ) {
                env.extensionPoints.presentCaptureTool?(tab.id, true)
            }
            iconActionButton(
                symbol: "doc.plaintext",
                accessibilityLabel: readerIsPresented ? "Hide Reader" : "Show Reader",
                disabled: !hasLiveContentsForActionRow,
                unavailableReason: "No page is open to show in Reader."
            ) {
                env.siteControlPresentedTabID = nil
                ReaderCoordinator.shared.toggle(tabID: tab.id, env: env)
            }
            iconActionButton(
                symbol: readingAloud ? "speaker.slash" : "speaker.wave.2",
                accessibilityLabel: readingAloud ? "Stop Reading Aloud" : "Read Aloud",
                disabled: !hasLiveContentsForActionRow,
                unavailableReason: "No page is open to read aloud."
            ) {
                env.siteControlPresentedTabID = nil
                ReaderCoordinator.shared.toggleReadAloud(tabID: tab.id, env: env)
            }
        }
        .padding(.horizontal, OrbitMetrics.siteControlRowHorizontalMargin)
        .padding(.vertical, 10)
    }

    private func iconActionButton(
        symbol: String,
        accessibilityLabel: String,
        disabled: Bool = false,
        unavailableReason: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: OrbitMetrics.iconMedium, weight: .medium))
                .frame(maxWidth: .infinity)
                .frame(height: OrbitMetrics.siteControlActionButtonHeight)
                .orbitThemedTile(chrome, cornerRadius: OrbitMetrics.siteControlActionButtonCornerRadius)
        }
        .buttonStyle(pressStyle)
        .disabled(disabled)
        .orbitTooltip(disabled ? (unavailableReason ?? "") : "")
        .accessibilityLabel(disabled ? "\(accessibilityLabel): unavailable" : accessibilityLabel)
    }


    static func isExtensionsSectionVisible(engine: (any BrowserEngine)?) -> Bool {
        engine?.capabilities.contains(.extensions) ?? false
    }

    static func enabledExtensionCount(engine: (any BrowserEngine)?) -> Int {
        guard let engine else { return 0 }
        return engine.loadedExtensions(session: engine.defaultSession).filter(\.isEnabled).count
    }

    private var extensionsSubtitle: String {
        let count = Self.enabledExtensionCount(engine: env.engine)
        return count == 0 ? "No extensions enabled" : "\(count) extension\(count == 1 ? "" : "s") enabled"
    }

    struct ExtensionActionEntry: Identifiable {
        var id: String { extensionInfo.id }
        var extensionInfo: LoadedExtension
        var manifest: ChromeExtensionManifest
        var popupURL: URL
        var actionIconFileURL: URL?
        // Decoded when the row is built. The popover body re-evaluates on navigation ticks; reading the files there repeats the same decode.
        var actionIconImage: NSImage?
        var extensionIconImage: NSImage?
        var optionsURL: URL?
        var optionsPresentation: ExtensionActionPopupSupport.OptionsPagePresentation
        var isPendingActivation: Bool
        // What chrome.action last set for this row's tab: badge, dynamically set icon and the per-tab enabled bit.
        var actionState: ExtensionActionState = ExtensionActionState()

        var badgeText: String? { ExtensionActionPopupSupport.displayBadgeText(actionState.badgeText) }
        // chrome.action.setTitle overrides the manifest's default_title.
        var accessibleTitle: String {
            if !actionState.title.isEmpty { return actionState.title }
            return manifest.actionTitle ?? extensionInfo.name
        }
    }


    struct OpenExtensionPopup: Equatable {
        enum Kind: Equatable { case action, options }
        var extensionID: String
        var kind: Kind
    }

    enum ExtensionPopupPresentation: Equatable {
        case pendingActivation
        case live(url: URL)
    }

    // The single decision of what a click on an extension's action or options icon should do — never a chrome-extension:// URL for one the engine has not loaded yet.
    static func presentation(for entry: ExtensionActionEntry, url: URL) -> ExtensionPopupPresentation {
        entry.isPendingActivation ? .pendingActivation : .live(url: url)
    }

    // Toggle semantics: requesting the popup that is already open closes it; requesting any other one replaces whatever was open, so only one is ever represented.
    static func nextOpenExtensionPopup(current: OpenExtensionPopup?, requesting target: OpenExtensionPopup) -> OpenExtensionPopup? {
        current == target ? nil : target
    }

    // session is the pane's own session, not engine.defaultSession: an Incognito window's tab and the default profile can disagree about persistence inside the same running engine.
    static func extensionActionEntries(
        engine: (any BrowserEngine)?,
        session: (any EngineSession)?,
        tabID: Int32? = nil
    ) -> [ExtensionActionEntry] {
        guard let engine, let session else { return [] }
        let sessionIsPersistent = session.isPersistent
        let actionStates = engine.extensionActionStates
        let installed = engine.loadedExtensions(session: session).filter { $0.isEnabled && $0.hasToolbarAction }
        return installed.compactMap { extensionInfo -> ExtensionActionEntry? in
            guard let manifest = try? ChromeExtensionManifest.read(fromDirectory: extensionInfo.directory) else {
                return nil
            }
            let actionState = actionStates.state(extensionID: extensionInfo.id, tabID: tabID)
            let popupPath = ExtensionActionPopupSupport.effectiveActionPopupPath(
                extensionID: extensionInfo.id,
                manifestPopupPath: manifest.actionPopupPath,
                engineReportedPopupURL: actionState.popupURLString,
                popupOverride: ChromeExtensionAPI.actionPopupOverride(for: extensionInfo.id)
            )
            guard let popupURL = ExtensionActionPopupSupport.actionPopupURL(
                extensionID: extensionInfo.id,
                isEnabled: extensionInfo.isEnabled,
                hasToolbarAction: extensionInfo.hasToolbarAction,
                manifestKey: manifest.key,
                actionPopupPath: popupPath,
                sessionIsPersistent: sessionIsPersistent,
                directory: extensionInfo.directory,
                idIsEngineAssigned: extensionInfo.idIsEngineAssigned
            ) else { return nil }
            let optionsURL = ExtensionActionPopupSupport.optionsPageURL(
                extensionID: extensionInfo.id,
                isEnabled: extensionInfo.isEnabled,
                manifestKey: manifest.key,
                optionsPagePath: manifest.optionsPagePath,
                sessionIsPersistent: sessionIsPersistent,
                directory: extensionInfo.directory,
                idIsEngineAssigned: extensionInfo.idIsEngineAssigned
            )
            let actionIconFileURL = ExtensionActionPopupSupport.actionIconFileURL(
                extensionDirectory: extensionInfo.directory,
                relativePath: manifest.actionIconRelativePath
            )
            let icons = resolvedExtensionIcons(
                iconPNG: actionState.iconPNG,
                actionIconFileURL: actionIconFileURL,
                extensionIconURL: extensionInfo.iconURL
            )
            return ExtensionActionEntry(
                extensionInfo: extensionInfo,
                manifest: manifest,
                popupURL: popupURL,
                actionIconFileURL: actionIconFileURL,
                actionIconImage: icons.action,
                extensionIconImage: icons.fallback,
                optionsURL: optionsURL,
                optionsPresentation: ExtensionActionPopupSupport.optionsPagePresentation(optionsOpenInTab: manifest.optionsOpenInTab),
                isPendingActivation: ExtensionActionPopupSupport.requiresRestartToActivate(isActivatedInRunningEngine: extensionInfo.isActivated),
                actionState: actionState
            )
        }
    }

    // Action icon wins, including a chrome.action.setIcon payload. The extension icon is read only when that icon is absent, matching actionIconChoice.
    private static func resolvedExtensionIcons(
        iconPNG: Data?,
        actionIconFileURL: URL?,
        extensionIconURL: URL?
    ) -> (action: NSImage?, fallback: NSImage?) {
        let action = iconPNG.flatMap { NSImage(data: $0) } ?? actionIconFileURL.flatMap { NSImage(contentsOf: $0) }
        guard action == nil else { return (action, nil) }
        return (nil, extensionIconURL.flatMap { NSImage(contentsOf: $0) })
    }

    private func reloadExtensionActionEntries() {
        env.materializeDeferredNativePage(tab.id)
        extensionActionEntries = Self.extensionActionEntries(
            engine: env.engine,
            session: env.webContents[tab.id]?.session,
            tabID: (env.engine as? WebKitEngine)?.numericID(for: tab.id)
        )
    }

    @ViewBuilder
    private var extensionActionIconGrid: some View {
        if !extensionActionEntries.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 36, maximum: 36), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(extensionActionEntries) { entry in
                    extensionActionIcon(entry)
                }
            }
            .padding(.horizontal, OrbitMetrics.siteControlRowHorizontalMargin)
            .padding(.top, 8)
        }
    }

    // orbitHoverPopover, not a plain SwiftUI .popover: a plain .popover nested here risks click-eating (its .transient default consumes the next outside click) and a detached environment that doesn't inherit @Environment(AppEnvironment.self).
    private func extensionActionIcon(_ entry: ExtensionActionEntry) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Button {
                presentExtensionPopup(for: entry, kind: .action, url: entry.popupURL)
            } label: {
                ZStack(alignment: .topTrailing) {
                    extensionActionIconImage(entry)
                        .frame(width: 36, height: 36)
                        .orbitThemedTile(chrome, cornerRadius: OrbitMetrics.siteControlActionButtonCornerRadius, dimsWhenDisabled: false)
                        // Reflects chrome.action.disable() for this tab, using the same disabled-opacity token as OrbitButton.
                        .opacity(entry.actionState.isEnabled ? 1 : OrbitControlMetrics.buttonDisabledOpacity)

                    if let badgeText = entry.badgeText {
                        extensionActionBadge(badgeText, state: entry.actionState)
                            .opacity(entry.actionState.isEnabled ? 1 : OrbitControlMetrics.buttonDisabledOpacity)
                    }
                }
            }
            .buttonStyle(pressStyle)
            .disabled(!entry.actionState.isEnabled)
            .accessibilityLabel(entry.accessibleTitle)
            .orbitTooltip(entry.accessibleTitle)
            .orbitHoverPopover(isPresented: extensionPopupBinding(for: entry.id, kind: .action), preferredEdge: .minY) {
                extensionPopupContent(entry: entry, kind: .action)
            }

            if let optionsURL = entry.optionsURL {
                extensionOptionsAffordance(entry: entry, optionsURL: optionsURL)
            }
        }
    }

    private func extensionActionBadge(_ text: String, state: ExtensionActionState) -> some View {
        let fill = state.badgeBackgroundColor.isUnset
            ? (chrome?.accent ?? OrbitControlColor.extensionBadgeFill(for: colorScheme))
            : Color(state.badgeBackgroundColor)
        let foreground = state.badgeTextColor.isUnset
            ? (chrome?.accentContrast ?? OrbitControlColor.extensionBadgeText)
            : Color(state.badgeTextColor)
        return Text(text)
            .font(.system(size: OrbitControlMetrics.extensionBadgeFontSize, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(foreground)
            .padding(.horizontal, OrbitControlMetrics.extensionBadgeHorizontalPadding)
            .frame(
                minWidth: OrbitControlMetrics.extensionBadgeMinimumWidth,
                minHeight: OrbitControlMetrics.extensionBadgeHeight
            )
            .background(
                RoundedRectangle(cornerRadius: OrbitControlMetrics.extensionBadgeCornerRadius, style: .continuous)
                    .fill(fill)
            )
            .fixedSize()
            .offset(x: 4, y: -4)
    }

    @ViewBuilder
    private func extensionActionIconImage(_ entry: ExtensionActionEntry) -> some View {
        // chrome.action.setIcon wins over anything on disk: the extension set it for this exact tab, and the manifest icon is only the fallback.
        switch ExtensionActionPopupSupport.actionIconChoice(
            hasActionIcon: entry.actionIconImage != nil,
            hasExtensionIcon: entry.extensionIconImage != nil
        ) {
        case .actionIcon:
            Image(nsImage: entry.actionIconImage!)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(7)
        case .extensionIcon:
            Image(nsImage: entry.extensionIconImage!)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(7)
        case .genericGlyph:
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.system(size: 15))
                .foregroundStyle(secondaryText)
        }
    }

    private func extensionOptionsAffordance(entry: ExtensionActionEntry, optionsURL: URL) -> some View {
        Group {
            switch entry.optionsPresentation {
            case .tab:
                Button {
                    env.siteControlPresentedTabID = nil
                    _ = env.openTab(url: optionsURL, in: tab.spaceID)
                } label: {
                    extensionOptionsGlyph
                }
                .buttonStyle(.plain)
            case .panel:
                Button {
                    presentExtensionPopup(for: entry, kind: .options, url: optionsURL)
                } label: {
                    extensionOptionsGlyph
                }
                .buttonStyle(.plain)
                .orbitHoverPopover(isPresented: extensionPopupBinding(for: entry.id, kind: .options), preferredEdge: .minY) {
                    extensionPopupContent(entry: entry, kind: .options)
                }
            }
        }
        .accessibilityLabel("\(entry.extensionInfo.name) options")
        .orbitTooltip("\(entry.extensionInfo.name) options")
    }

    private var extensionOptionsGlyph: some View {
        Image(systemName: "gearshape.fill")
            .font(.system(size: 7, weight: .semibold))
            .foregroundStyle(chrome?.accentContrast ?? .white)
            .padding(3)
            .background(Circle().fill(chrome?.accent ?? Color.secondary))
            .offset(x: 3, y: 3)
    }

    @ViewBuilder
    private func extensionPopupContent(entry: ExtensionActionEntry, kind: OpenExtensionPopup.Kind) -> some View {
        if openExtensionPopup == OpenExtensionPopup(extensionID: entry.id, kind: kind) {
            if entry.isPendingActivation {
                ExtensionPendingActivationView(extensionName: entry.extensionInfo.name)
            } else if let model = activeExtensionPopupModel {
                ExtensionActionPopupView(model: model)
            }
        }
    }

    private func presentExtensionPopup(for entry: ExtensionActionEntry, kind: OpenExtensionPopup.Kind, url: URL) {
        let target = OpenExtensionPopup(extensionID: entry.id, kind: kind)
        let next = Self.nextOpenExtensionPopup(current: openExtensionPopup, requesting: target)
        closeExtensionPopup()
        guard next != nil else { return }

        switch Self.presentation(for: entry, url: url) {
        case .pendingActivation:
            openExtensionPopup = target
        case .live(let url):
            guard let engine = env.engine, let session = env.webContents[tab.id]?.session else { return }
            let model = ExtensionActionPopupModel(engine: engine, session: session, url: url)
            model.onCloseRequested = { closeExtensionPopup() }
            model.start()
            activeExtensionPopupModel = model
            openExtensionPopup = target
        }
    }

    // Cleared whether or not the extension has an icon here, so an _execute_action for an extension with no popup does not re-fire later.
    private func openPendingExtensionActionIfRequested() {
        guard let requested = env.pendingExtensionActionID else { return }
        env.pendingExtensionActionID = nil
        guard let entry = extensionActionEntries.first(where: { $0.id == requested }) else { return }
        presentExtensionPopup(for: entry, kind: .action, url: entry.popupURL)
    }

    private func closeExtensionPopup() {
        activeExtensionPopupModel?.teardown()
        activeExtensionPopupModel = nil
        openExtensionPopup = nil
    }

    private func extensionPopupBinding(for id: String, kind: OpenExtensionPopup.Kind) -> Binding<Bool> {
        let identity = OpenExtensionPopup(extensionID: id, kind: kind)
        return Binding(
            get: { openExtensionPopup == identity },
            set: { isPresented in
                guard !isPresented, openExtensionPopup == identity else { return }
                closeExtensionPopup()
            }
        )
    }


    private func settingsRowContent(symbol: String, title: String, value: String, isInteractive: Bool = true) -> some View {
        HStack(spacing: OrbitMetrics.siteControlRowBadgeToTextGap) {
            ZStack {
                Circle()
                    .fill(chrome?.restFill ?? OrbitThemedTileBackground.legacyFill)
                    .frame(width: OrbitMetrics.siteControlRowBadgeDiameter, height: OrbitMetrics.siteControlRowBadgeDiameter)
                Image(systemName: symbol)
                    .font(.system(size: OrbitMetrics.siteControlRowBadgeGlyphSize, weight: .medium))
            }
            VStack(alignment: .leading, spacing: OrbitControlMetrics.settingsRowLabelSpacing) {
                Text(title)
                    .font(.system(size: OrbitMetrics.siteControlRowTitleFontSize, weight: .semibold))
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: OrbitMetrics.siteControlRowValueFontSize))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OrbitMetrics.siteControlRowHorizontalMargin)
        .frame(height: OrbitMetrics.siteControlRowPitch)
        .contentShape(Rectangle())
        .orbitThemedRowHighlight(isInteractive ? chrome : nil, cornerRadius: OrbitMetrics.siteControlActionButtonCornerRadius)
    }

    private var extensionsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            extensionActionIconGrid
            Button {
                openExtensionsPanel()
            } label: {
                settingsRowContent(symbol: "puzzlepiece.extension", title: "Extensions", value: extensionsSubtitle)
            }
            .buttonStyle(pressStyle)
            .accessibilityLabel("Extensions: \(extensionsSubtitle)")
        }
    }


    // A sheet on the popover sat off screen, dragged the browser window and blocked quitting, so this is its own panel.
    private func openExtensionsPanel() {
        let keyWindow = NSApp.keyWindow
        let anchor = keyWindow?.parent ?? keyWindow ?? NSApp.mainWindow
        ExtensionsPanelController.shared.show(env: env, anchorWindow: anchor)
        env.siteControlPresentedTabID = nil
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(.system(size: OrbitControlMetrics.sectionHeaderFontSize, weight: .semibold))
                .foregroundStyle(secondaryText)
                .padding(.horizontal, OrbitMetrics.siteControlRowHorizontalMargin)
                .padding(.bottom, 4)

            permissionSection
            certificateExceptionRow

            settingsRowContent(symbol: "pip", title: "Picture-in-Picture", value: "Automatic", isInteractive: false)

            Button {
                isAutoPeekEnabled.toggle()
                Self.setOpenLinksInModal(isAutoPeekEnabled)
            } label: {
                settingsRowContent(
                    symbol: "macwindow.on.rectangle",
                    title: "Open Links in Modal",
                    value: isAutoPeekEnabled ? "While Pinned" : "Off"
                )
            }
            .buttonStyle(pressStyle)

            darkModeRow

            siteDataRows
            developerToolsRow

            Button {
                developerModeEnabled = DeveloperModeSettings.toggle()
            } label: {
                settingsRowContent(symbol: "hammer", title: "Developer Mode", value: developerModeEnabled ? "On" : "Off")
            }
            .buttonStyle(pressStyle)
        }
        .padding(.vertical, 10)
    }


    private var darkModeRow: some View {
        let hostKey = darkModeHostKey
        let isOn = isDarkModeOn
        return Button {
            guard hostKey != nil else { return }
            if env.webContents[tab.id] != nil {
                DarkModeRevealCenter.shared.toggle(tabID: tab.id, env: env, origin: .topTrailing)
            }
        } label: {
            settingsRowContent(symbol: "moon", title: "Dark Mode", value: isOn ? "On" : "Off")
        }
        .buttonStyle(pressStyle)
        .disabled(hostKey == nil)
        .orbitTooltip(hostKey == nil ? "Dark Mode works on web pages." : "")
        .accessibilityLabel("Dark Mode for \(host)")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    // Gate and effect must agree: checking only the engine capability while the action reaches through env.webContents[tab.id] would let an engine with no active tab look enabled while pressing it silently does nothing.
    private var isDeveloperToolsAvailable: Bool {
        Self.isDeveloperToolsAvailable(capabilities: env.engineCapabilities) && env.webContents[tab.id] != nil
    }

    static func isDeveloperToolsAvailable(capabilities: EngineCapabilities) -> Bool {
        capabilities.contains(.developerTools)
    }

    private var developerToolsUnavailableReason: String {
        guard Self.isDeveloperToolsAvailable(capabilities: env.engineCapabilities) else {
            return EngineCapabilityCopy.developerToolsUnavailable
        }
        return "No page is open in this pane to inspect."
    }

    private var developerToolsRow: some View {
        let available = isDeveloperToolsAvailable
        return Button {
            env.webContents[tab.id]?.showOrbitDeveloperTools()
        } label: {
            settingsRowContent(
                symbol: "chevron.left.forwardslash.chevron.right",
                title: "Developer Tools",
                value: available ? "Open" : "Unavailable"
            )
        }
        .buttonStyle(pressStyle)
        .disabled(!available)
        .orbitTooltip(available ? "" : developerToolsUnavailableReason)
        .accessibilityLabel(available ? "Developer Tools" : "Developer Tools: unavailable. \(developerToolsUnavailableReason)")
    }


    // Both rows act on this site only; `.done` means the call returned, not that removal was verified.
    private var siteDataRows: some View {
        Group {
            Button {
                clearCookiesForThisSite()
            } label: {
                settingsRowContent(symbol: "network", title: "Clear Cookies for This Site", value: cookiesClearState.label)
            }
            .buttonStyle(pressStyle)
            .disabled(env.webContents[tab.id]?.session == nil || cookiesClearState == .clearing)
            .accessibilityLabel("Clear Cookies for This Site, scoped to \(host) only")

            Button {
                clearCacheForThisSite()
            } label: {
                settingsRowContent(symbol: "internaldrive", title: "Clear Cache for This Site", value: cacheClearState.label)
            }
            .buttonStyle(pressStyle)
            .disabled(env.engine == nil || env.webContents[tab.id]?.session == nil || cacheClearState == .clearing)
            .accessibilityLabel("Clear Cache for This Site, scoped to \(host) only")
        }
    }

    enum ClearActionState: Equatable {
        case idle
        case clearing
        case done

        var label: String {
            switch self {
            case .idle: return "Clear"
            case .clearing: return "Clearing…"
            case .done: return "Cleared"
            }
        }
    }

    // internal, not private: the wiring test awaits this bounded duration instead of guessing one.
    static let clearActionFeedbackDuration: Duration = .seconds(1.5)

    private func clearCookiesForThisSite() {
        guard let session = env.webContents[tab.id]?.session else { return }
        let origin = tab.url
        cookiesClearState = .clearing
        Task { @MainActor in
            await session.deleteCookies(for: origin)
            cookiesClearState = .done
            try? await Task.sleep(for: Self.clearActionFeedbackDuration)
            if cookiesClearState == .done { cookiesClearState = .idle }
        }
    }

    private func clearCacheForThisSite() {
        guard let engine = env.engine else { return }
        let pages = env.visiblePagesForCacheReload(around: tab.id)
        guard !pages.isEmpty else { return }
        cacheClearState = .clearing
        Task { @MainActor in
            await engine.clearCacheAndReloadVisiblePages(pages)
            cacheClearState = .done
            try? await Task.sleep(for: Self.clearActionFeedbackDuration)
            if cacheClearState == .done { cacheClearState = .idle }
        }
    }


    // EngineSession.contentSetting(_:for:)/setContentSetting(_:for:url:) read and write the session's persisted per-site decisions (WebKitSession's ContentSettings file) — one store, not a shadow copy.

    struct PermissionRow: Identifiable, Equatable {
        var kind: PermissionKind
        var setting: ContentSetting

        var id: PermissionKind { kind }
        var title: String { kind.displayName }

        var valueLabel: String {
            switch setting {
            case .allow: return "Allowed"
            case .block: return "Blocked"
            case .ask, .unsupported: return ""
            }
        }
    }

    static let permissionDisplayOrder: [PermissionKind] = [
        .geolocation,
        .camera,
        .microphone,
        .notifications,
        .clipboardRead,
        .screenCapture,
        .midi,
        .sensors,
        .protectedMediaIdentifier,
        .fileSystemWrite,
    ]

    // Rows appear only for a stored .allow/.block; .ask means the site has never been answered.
    static func permissionRows(
        origin: URL?,
        session: (any EngineSession)?,
        manageable: Set<PermissionKind>
    ) -> [PermissionRow] {
        guard let origin, let session, ContentSettingOrigin.normalize(origin) != nil else { return [] }
        return permissionDisplayOrder.compactMap { kind in
            guard manageable.contains(kind) else { return nil }
            let setting = session.contentSetting(kind, for: origin)
            guard setting == .allow || setting == .block else { return nil }
            return PermissionRow(kind: kind, setting: setting)
        }
    }

    static func setPermission(
        _ setting: ContentSetting,
        kind: PermissionKind,
        origin: URL,
        session: any EngineSession
    ) {
        session.setContentSetting(setting, for: kind, url: origin)
    }

    static func permissionMenuEntries(
        for row: PermissionRow,
        origin: URL,
        session: any EngineSession,
        onChange: @escaping () -> Void
    ) -> [OrbitContextMenuEntry] {
        let choices: [(ContentSetting, String)] = [(.allow, "Allow"), (.block, "Block"), (.ask, "Ask")]
        return choices.map { choice in
            .item(OrbitContextMenuItem(title: choice.1, isChecked: row.setting == choice.0) {
                setPermission(choice.0, kind: row.kind, origin: origin, session: session)
                onChange()
            })
        }
    }

    private var permissionSection: some View {
        ForEach(permissionRows) { row in
            OrbitMenuButton(entries: {
                OrbitMenuThemeSource.shared.adopt(environment: env, spaceID: tab.spaceID)
                guard let session = env.webContents[tab.id]?.session else { return [] }
                return Self.permissionMenuEntries(for: row, origin: tab.url, session: session) {
                    reloadPermissionRows()
                }
            }) {
                settingsRowContent(symbol: Self.symbolName(for: row.kind), title: row.title, value: row.valueLabel)
            }
            .accessibilityLabel("\(row.title): \(row.valueLabel)")
        }
    }

    static func certificateException(for url: URL, session: (any EngineSession)?) -> CertificateException? {
        guard let session else { return nil }
        return CertificateExceptionStore.store(persistent: session.isPersistent)
            .exceptions(for: url, profile: session.identifier).first
    }

    static func removeCertificateException(_ exception: CertificateException, contents: any WebContents) {
        CertificateExceptionStore.store(persistent: contents.session.isPersistent)
            .remove(host: exception.host, port: exception.port, profile: exception.profile)
        contents.reload(ignoringCache: true)
    }

    @ViewBuilder
    private var certificateExceptionRow: some View {
        if let contents = env.webContents[tab.id],
           let exception = Self.certificateException(for: tab.url, session: contents.session) {
            Button {
                Self.removeCertificateException(exception, contents: contents)
                env.siteControlPresentedTabID = nil
            } label: {
                settingsRowContent(
                    symbol: "exclamationmark.shield",
                    title: "Certificate Exception",
                    value: "Remove (approved \(exception.approvedAt.formatted(date: .abbreviated, time: .omitted)))"
                )
            }
            .buttonStyle(pressStyle)
            .accessibilityLabel("Remove the certificate exception for \(exception.host) and reload")
        }
    }

    static func symbolName(for kind: PermissionKind) -> String {
        switch kind {
        case .geolocation: return "location.fill"
        case .camera: return "camera.fill"
        case .microphone: return "mic.fill"
        case .notifications: return "bell.fill"
        case .clipboardRead: return "doc.on.clipboard"
        case .screenCapture: return "rectangle.on.rectangle"
        case .midi: return "pianokeys"
        case .sensors: return "gyroscope"
        case .protectedMediaIdentifier: return "play.rectangle.fill"
        case .fileSystemWrite: return "folder.fill"
        }
    }

    private func reloadPermissionRows() {
        permissionRows = Self.permissionRows(
            origin: tab.url,
            session: env.webContents[tab.id]?.session,
            manageable: env.engine?.manageableContentSettings ?? []
        )
    }

    private var secureFooter: some View {
        HStack(spacing: 0) {
            HStack(spacing: OrbitMetrics.siteControlFooterGlyphToTextGap) {
                lockGlyph
                    .font(.system(size: OrbitMetrics.siteControlFooterGlyphSize))
                Text(env.webContents[tab.id]?.navigationState.security == .secure ? "Secure" : securityLabel)
                    .font(.system(size: OrbitMetrics.siteControlFooterLabelFontSize, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, OrbitMetrics.siteControlFooterPillHorizontalPadding)
            .frame(height: OrbitMetrics.siteControlFooterPillHeight)
            .background(Capsule().fill(chrome?.restFill ?? OrbitThemedTileBackground.legacyFill))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OrbitMetrics.siteControlRowHorizontalMargin)
        .padding(.vertical, 10)
    }

    private var activeBoostsSubtitle: String {
        let count = env.boostStore.boosts(forHost: host).filter(\.isEnabled).count
        return count == 0 ? "No active Boosts" : "\(count) active Boost\(count == 1 ? "" : "s")"
    }


    // NSSharingServicePicker.show(relativeTo:of:preferredEdge:) needs a real, non-zero-rect NSView to hang the presentation off — SharePickerClickCatchingView below is that anchor.
    private var shareIconButton: some View {
        let url = tab.url
        let isAvailable = hasLiveContentsForActionRow
        return Image(systemName: "square.and.arrow.up")
            .font(.system(size: OrbitMetrics.iconMedium, weight: .medium))
            .frame(maxWidth: .infinity)
            .frame(height: OrbitMetrics.siteControlActionButtonHeight)
            .orbitThemedTile(chrome, cornerRadius: OrbitMetrics.siteControlActionButtonCornerRadius, dimsWhenDisabled: false)
            .overlay {
                #if DEBUG
                if isAvailable, !screenshotModeRepresentableDisabled {
                    SharePickerCatcher(urls: [url])
                }
                #else
                if isAvailable {
                    SharePickerCatcher(urls: [url])
                }
                #endif
            }
            .accessibilityLabel(isAvailable ? "Share" : "Share: unavailable")
            .orbitTooltip(isAvailable ? "" : "No page is open to share.")
    }
}

private final class SharePickerClickCatchingView: NSView, OrbitClickCatching, NSSharingServicePickerDelegate {
    var urls: [URL] = []

    private var activePicker: NSSharingServicePicker?

    override func mouseDown(with event: NSEvent) {
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        picker.delegate = self
        activePicker = picker
        // bounds, not .zero: this view's own bounds are the Share button's real on-screen rect.
        picker.show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        activePicker = nil
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        orbitContainsHitTestPoint(point) ? self : nil
    }
}

private struct SharePickerCatcher: NSViewRepresentable {
    var urls: [URL]

    func makeNSView(context: Context) -> SharePickerClickCatchingView {
        let view = SharePickerClickCatchingView()
        view.urls = urls
        return view
    }

    func updateNSView(_ nsView: SharePickerClickCatchingView, context: Context) {
        nsView.urls = urls
    }
}

final class ExtensionsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

@MainActor
final class ExtensionsPanelController: NSObject, NSWindowDelegate {
    static let shared = ExtensionsPanelController()

    static let contentWidth: CGFloat = 480
    static let padding: CGFloat = SettingsMetrics.contentHorizontalPadding
    static let preferredHeight: CGFloat = 560
    static let screenMargin: CGFloat = 12

    private(set) var panel: ExtensionsPanel?
    private var eventMonitor: Any?
    private var screenObserver: NSObjectProtocol?

    var isPresented: Bool { panel != nil }

    func show(env: AppEnvironment, anchorWindow: NSWindow?) {
        if let panel {
            place(panel, anchorWindow: anchorWindow)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = ExtensionsPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + Self.padding * 2, height: Self.preferredHeight),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Extensions"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = NSColor(SettingsPalette.contentBackground)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ExtensionsPanelContent().environment(env))
        self.panel = panel
        place(panel, anchorWindow: anchorWindow)
        installMonitors(for: panel)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? ExtensionsPanel, closing === panel else { return }
        removeMonitors()
        panel = nil
        closing.delegate = nil
        closing.contentView = nil
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as? ExtensionsPanel === panel else { return }
        keepOnScreen(panel)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let panel, notification.object as? ExtensionsPanel === panel else { return }
        keepOnScreen(panel)
    }

    static func frame(size: NSSize, anchor: NSRect?, visible: NSRect) -> NSRect {
        let bounds = visible.insetBy(dx: screenMargin, dy: screenMargin)
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        let reference = anchor ?? visible
        var origin = NSPoint(x: reference.midX - width / 2, y: reference.maxY - height - 72)
        if anchor == nil { origin.y = reference.midY - height / 2 }
        return clamped(NSRect(origin: origin, size: NSSize(width: width, height: height)), into: visible)
    }

    static func clamped(_ frame: NSRect, into visible: NSRect) -> NSRect {
        let bounds = visible.insetBy(dx: screenMargin, dy: screenMargin)
        var result = frame
        result.size.width = min(result.width, bounds.width)
        result.size.height = min(result.height, bounds.height)
        result.origin.x = min(max(result.minX, bounds.minX), bounds.maxX - result.width)
        result.origin.y = min(max(result.minY, bounds.minY), bounds.maxY - result.height)
        return result
    }

    private func place(_ panel: NSPanel, anchorWindow: NSWindow?) {
        let screen = anchorWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = NSSize(width: Self.contentWidth + Self.padding * 2, height: Self.preferredHeight)
        panel.setFrame(Self.frame(size: size, anchor: anchorWindow?.frame, visible: visible), display: true)
    }

    private func keepOnScreen(_ panel: NSPanel) {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = Self.clamped(panel.frame, into: visible)
        if target != panel.frame {
            panel.setFrame(target, display: true, animate: false)
        }
    }

    private func installMonitors(for panel: ExtensionsPanel) {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak panel] event in
            guard let self, let panel else { return event }
            return self.handle(event, panel: panel)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.keepOnScreen(panel)
            }
        }
    }

    private func handle(_ event: NSEvent, panel: ExtensionsPanel) -> NSEvent? {
        let isBusy = panel.attachedSheet != nil || NSApp.modalWindow != nil
        switch event.type {
        case .keyDown:
            guard event.keyCode == 53, event.window === panel, !isBusy else { return event }
            panel.performClose(nil)
            return nil
        default:
            guard !isBusy, let window = event.window else { return event }
            if window === panel || window.sheetParent === panel || window.parent === panel { return event }
            panel.performClose(nil)
            return event
        }
    }

    private func removeMonitors() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }
}

private struct ExtensionsPanelContent: View {
    var body: some View {
        ScrollView {
            ExtensionsSettingsPane()
                .frame(width: ExtensionsPanelController.contentWidth, alignment: .leading)
                .padding(ExtensionsPanelController.padding)
        }
        .frame(
            width: ExtensionsPanelController.contentWidth + ExtensionsPanelController.padding * 2,
            alignment: .top
        )
        .frame(maxHeight: .infinity, alignment: .top)
        .background(SettingsPalette.contentBackground)
    }
}
