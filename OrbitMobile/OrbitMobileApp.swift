import SwiftUI
import UIKit
import WebKit

// uikit owns the window so orbit can drive the status bar style from the page colour, which a swiftui App cannot.
@main
final class OrbitAppDelegate: UIResponder, UIApplicationDelegate {
    let services = OrbitServices(launch: .current())

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        // ends live activities left over from a previous run straight away rather than on the first download.
        _ = MobileDownloadManager.shared
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Orbit", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = OrbitSceneDelegate.self
        return configuration
    }

    // a window that held the shared selection was closed for good, so another window takes it over.
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        let discardedShared = sceneSessions.contains { BrowserWindowRestoration(userInfo: $0.userInfo)?.followsSharedSelection == true }
        if discardedShared { services.adoptSharedSelectionIfNeeded() }
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        services.handleMemoryWarning()
    }

    // cloudkit's silent pushes wake the app so another device's changes arrive without opening orbit.
    nonisolated func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await refreshFromPush()
    }

    private func refreshFromPush() async -> UIBackgroundFetchResult {
        guard let sync = services.sync else { return .noData }
        await sync.refreshNow()
        return .newData
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        // orbit's own new window starts in the space the current window shows, so it replaces the system's.
        builder.replace(menu: .newItem, with: UIMenu(options: .displayInline, children: [
            UIKeyCommand(title: "New Tab", action: #selector(BrowserHostingController.newTab), input: "t", modifierFlags: .command),
            UIKeyCommand(title: "New Window", action: #selector(BrowserHostingController.newWindow), input: "n", modifierFlags: .command),
            UIKeyCommand(title: "Open Location", action: #selector(BrowserHostingController.openLocation), input: "l", modifierFlags: .command),
            UIKeyCommand(title: "Reopen Closed Tab", action: #selector(BrowserHostingController.reopenClosedTab), input: "t", modifierFlags: [.command, .shift]),
        ]))
        builder.insertSibling(UIMenu(title: "Tabs", children: [
            UIKeyCommand(title: "Show Tab Overview", action: #selector(BrowserHostingController.showTabOverview), input: "\\", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Toggle Sidebar", action: #selector(BrowserHostingController.toggleOrbitSidebar), input: "s", modifierFlags: .command),
            UIKeyCommand(title: "Reload Page", action: #selector(BrowserHostingController.reloadPage), input: "r", modifierFlags: .command),
            UIKeyCommand(title: "Next Tab", action: #selector(BrowserHostingController.nextTab), input: UIKeyCommand.inputDownArrow, modifierFlags: [.command, .alternate]),
            UIKeyCommand(title: "Previous Tab", action: #selector(BrowserHostingController.previousTab), input: UIKeyCommand.inputUpArrow, modifierFlags: [.command, .alternate]),
            UIKeyCommand(title: "Next Space", action: #selector(BrowserHostingController.nextSpace), input: UIKeyCommand.inputRightArrow, modifierFlags: [.command, .alternate]),
            UIKeyCommand(title: "Previous Space", action: #selector(BrowserHostingController.previousSpace), input: UIKeyCommand.inputLeftArrow, modifierFlags: [.command, .alternate]),
            UIKeyCommand(title: "Pin Tab", action: #selector(BrowserHostingController.pinTab), input: "d", modifierFlags: .command),
            UIKeyCommand(title: "Close Tab", action: #selector(BrowserHostingController.closeTab), input: "w", modifierFlags: .command),
        ]), afterMenu: .view)
    }
}

final class OrbitSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var demoScreen: DemoScreenWindow?
    private(set) var browser: MobileBrowser?
    private var keyObserver: (any NSObjectProtocol)?
    // a tab a kept window was brought back to show, applied once the window is registered.
    private var pendingTabID: TabID?

    private var services: OrbitServices? { (UIApplication.shared.delegate as? OrbitAppDelegate)?.services }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene, let services else { return }
        let browser = makeBrowser(for: session, options: connectionOptions, services: services)
        browser.sceneSession = session
        browser.windowScene = windowScene
        services.register(browser)
        if let pendingTabID { browser.showTab(pendingTabID) }
        pendingTabID = nil
        browser.persistSelection()
        self.browser = browser
        let window = UIWindow(windowScene: windowScene)
        let host = BrowserHostingController(browser: browser)
        window.rootViewController = host
        if let appearance = browser.launch.appearance {
            window.overrideUserInterfaceStyle = appearance == .dark ? .dark : .light
        }
        if let frame = browser.launch.windowFrame {
            let screen = DemoScreenWindow.make(in: windowScene)
            screen.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
            demoScreen = screen
            window.frame = DemoScreenWindow.clamp(frame, to: screen.bounds)
            // the window's safe area comes from the screen's, cropped to its frame, as BrowserRootView applies it.
            host.safeAreaRegions = .keyboard
        }
        browser.cameraControl = CameraControlCoordinator(browser: browser, host: host)
        let touches = MultiTouchMonitor()
        touches.onTouch = { [weak browser] in browser?.cameraControl?.noteTouch() }
        window.addGestureRecognizer(touches)
        window.makeKeyAndVisible()
        self.window = window
        // side by side windows are all active; the one taking key focus takes the live page of a tab both show.
        keyObserver = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak browser] _ in
            MainActor.assumeIsolated { browser?.windowDidComeForward() }
        }
        for context in connectionOptions.urlContexts { browser.handleOpenURL(context.url) }
        browser.applySceneMetadata()
    }

    // the first window follows the store's own selection; any further window keeps its own. a window asked for with
    // New Window or Open in New Window starts in the requesting window's space, on a new tab or on that tab; a window
    // the system kept comes back as it was and then shows the tab it was asked for.
    private func makeBrowser(for session: UISceneSession, options: UIScene.ConnectionOptions, services: OrbitServices) -> MobileBrowser {
        let requester = services.frontWindow
        let request = options.userActivities.lazy.compactMap { BrowserWindowRequest(activity: $0) }.first
        if let request, let browser = restoredBrowser(for: session, options: options, services: services) {
            if case .showTab(let tabID) = request { pendingTabID = tabID }
            return browser
        }
        if let request {
            switch request {
            case .showTab(let tabID):
                guard let tab = services.store.tab(tabID) else { break }
                return MobileBrowser(services: services, spaceID: tab.spaceID, tabBySpace: [tab.spaceID: tab.id])
            case .newWindow(let spaceID):
                let browser = MobileBrowser(services: services, spaceID: spaceID ?? requester?.activeSpace?.id, tabBySpace: [:])
                browser.beginNewTab()
                return browser
            }
        }
        if let browser = restoredBrowser(for: session, options: options, services: services) { return browser }
        let sharedIsTaken = services.sharedWindow != nil || otherSessionFollowsShared(than: session)
        if !sharedIsTaken { return MobileBrowser(services: services) }
        let browser = MobileBrowser(services: services, spaceID: requester?.activeSpace?.id, tabBySpace: [:])
        browser.beginNewTab()
        return browser
    }

    // a window coming back with what it showed, less the spaces and tabs that have gone since.
    private func restoredBrowser(for session: UISceneSession, options: UIScene.ConnectionOptions, services: OrbitServices) -> MobileBrowser? {
        guard let restored = Self.restoration(for: session, options: options) else { return nil }
        if restored.followsSharedSelection {
            guard services.sharedWindow != nil else { return MobileBrowser(services: services) }
            return MobileBrowser(services: services, spaceID: services.store.activeSpace?.id, tabBySpace: services.store.state.activeTabBySpace)
        }
        let sharedIsTaken = services.sharedWindow != nil || otherSessionFollowsShared(than: session)
        let resolved = restored.resolved(in: services.store)
        let browser = MobileBrowser(services: services, spaceID: resolved.spaceID, tabBySpace: resolved.tabBySpace)
        browser.fillRestoredSelection(pageURL: resolved.pageURL)
        if !sharedIsTaken { browser.adoptSharedSelection() }
        return browser
    }

    // the scene's own restoration activity first, then one handed over at connection, then the session's user info.
    private static func restoration(for session: UISceneSession, options: UIScene.ConnectionOptions) -> BrowserWindowRestoration? {
        if let saved = BrowserWindowRestoration(activity: session.stateRestorationActivity) { return saved }
        for activity in options.userActivities {
            if let saved = BrowserWindowRestoration(activity: activity) { return saved }
        }
        return BrowserWindowRestoration(userInfo: session.userInfo)
    }

    private func otherSessionFollowsShared(than session: UISceneSession) -> Bool {
        UIApplication.shared.openSessions.contains {
            $0 !== session && BrowserWindowRestoration(userInfo: $0.userInfo)?.followsSharedSelection == true
        }
    }

    func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
        browser?.restorationActivity
    }

    // the system hands a window request to a window that already shows its tab, or a dragged tab to this window.
    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        guard let request = BrowserWindowRequest(activity: userActivity) else { return }
        browser?.performWindowRequest(request)
    }

    // a rotation resizes every window to the scene; a demo window frame goes back to its own part of the screen. a
    // change of screen can also change whether ios opens further windows.
    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        defer { NotificationCenter.default.post(name: ScreenGeometryProbeView.remeasure, object: windowScene) }
        services?.refreshWindowCapability()
        guard let frame = browser?.launch.windowFrame, let demoScreen, let window else { return }
        window.frame = DemoScreenWindow.clamp(frame, to: demoScreen.bounds)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let browser else { return }
        browser.cameraControl?.tearDown()
        browser.cameraControl = nil
        browser.persistSelection()
        services?.unregister(browser)
        self.browser = nil
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts { browser?.handleOpenURL(context.url) }
    }

    // ios drops and delays cloudkit's silent pushes, so coming forward pulls whatever the other devices changed meanwhile.
    func sceneWillEnterForeground(_ scene: UIScene) {
        browser?.services.expireTemporaryTabs()
        guard let sync = browser?.sync else { return }
        Task { await sync.refreshNow() }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        browser?.refreshWindowCapability()
        browser?.windowDidComeForward()
        browser?.publishPresence()
        browser?.cameraControl?.setSceneActive(true)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        browser?.cameraControl?.setSceneActive(false)
        browser?.flushForBackground()
    }
}

// the status bar text follows whatever the page or space paints under it.
@MainActor
@Observable
final class StatusBarAppearance {
    var style: UIStatusBarStyle = .default
    // the duo's inner display is used like an ipad's, so the system status bar is hidden there and the toolbar carries
    // its own clock, connection and battery. the outer display keeps the system's, which fits its vertical bar column.
    var isHidden = false
    // the duo's inner display is used like an ipad's: no vertical bar column, and the status bar (hidden anyway) never
    // moves to a side. the outer display keeps the system's vertical layout, where its short side is worth saving.
    var disablesVerticalBar = false
}

final class BrowserHostingController: UIHostingController<AnyView> {
    private let browser: MobileBrowser
    private let appearance = StatusBarAppearance()

    init(browser: MobileBrowser) {
        self.browser = browser
        super.init(rootView: AnyView(BrowserRootView().environment(browser).environment(appearance)))
        observeAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("BrowserHostingController is created in code") }

    override var preferredStatusBarStyle: UIStatusBarStyle { appearance.style }
    override var prefersStatusBarHidden: Bool { appearance.isHidden }

    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior { appearance.disablesVerticalBar ? .disabled : .automatic }

    private func observeAppearance() {
        withObservationTracking {
            _ = appearance.style
            _ = appearance.isHidden
            _ = appearance.disablesVerticalBar
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                UIView.animate(withDuration: 0.25) { self.setNeedsStatusBarAppearanceUpdate() }
                if #available(iOS 27.1, *) { self.setNeedsUpdateOfVerticalBarConfiguration() }
                self.observeAppearance()
            }
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func validate(_ command: UICommand) {
        super.validate(command)
        // a key command keeps its shortcut, which UIWindowSceneActivationAction can't carry, so it hides itself here.
        if command.action == #selector(newWindow) {
            browser.refreshWindowCapability()
            if !browser.canOpenNewWindows { command.attributes.formUnion([.disabled, .hidden]) }
        }
    }

    @objc func newTab() { browser.beginNewTab() }
    @objc func newWindow() { browser.openNewWindow() }
    @objc func openLocation() { browser.beginEditingAddress() }
    @objc func reopenClosedTab() { browser.reopenLastClosed() }
    @objc func showTabOverview() { browser.showTabOverview() }
    // a window wide enough to dock the sidebar tucks it away or brings it back; a narrower one slides it over.
    @objc func toggleOrbitSidebar() {
        withAnimation(MobileMotion.standard) {
            if SidebarBrowserView.docksByDefault(width: view.bounds.width, verticalSizeClass: UserInterfaceSizeClass(traitCollection.verticalSizeClass)) {
                browser.isSidebarCollapsed.toggle()
            } else {
                browser.isSidebarPresented.toggle()
            }
        }
    }
    @objc func reloadPage() { browser.webTabForActive()?.webView.reload() }
    @objc func nextTab() { browser.stepTab(by: 1) }
    @objc func previousTab() { browser.stepTab(by: -1) }
    @objc func nextSpace() { browser.stepSpace(by: 1) }
    @objc func previousSpace() { browser.stepSpace(by: -1) }
    @objc func pinTab() { if let id = browser.activeTab?.id { browser.togglePin(id) } }
    @objc func closeTab() { if let id = browser.activeTab?.id { browser.close(id) } }
}

// picks the layout from the width the window actually has, never from the device model, so ipad windows,
// the iphone duo's two screens and phones in landscape all reflow the same way.
struct BrowserRootView: View {
    @Environment(MobileBrowser.self) private var browser

    static let sidebarMinimumWidth: CGFloat = 600

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
            ZStack {
                // a partly folded iphone duo gets the book or tabletop layout; otherwise width decides.
                DuoFoldSwitch {
                    if width >= Self.sidebarMinimumWidth {
                        SidebarBrowserView(width: width, height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom, safe: proxy.safeAreaInsets)
                    } else {
                        PhoneBrowserView()
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .overlay {
            if browser.services.launch.showsCutouts { DemoCutoutOverlay() }
        }
        .overlay {
            if let request = browser.commandBar {
                CommandBarView(request: request)
                    .id(request.id)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let toast = browser.toasts.current {
                MobileToastView(toast: toast) { browser.toasts.dismiss(toast.id) }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .frame(maxWidth: 520)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .passwordSavePrompt()
        .overlay { ReadAloudMiniPlayerHost() }
        .overlay { FloatingVideoOverlay() }
        .modifier(ReaderVoiceOverDriver())
        .animation(MobileMotion.standard, value: browser.commandBar)
        .pageDialogs()
        .modifier(StatusBarStyleDriver())
        .sheet(isPresented: Bindable(browser).isSettingsPresented) {
            MobileSettingsView().environment(browser).hidesStatusBarOnDuo()
        }
        .downloadsSheet()
        .boostSheet()
        .modifier(DemoWindowSafeArea(isActive: browser.launch.windowFrame != nil))
        .readsScreenGeometry()
        .background(SceneReader { browser.launch.applyOrientation(to: $0) })
        .modifier(SceneMetadataDriver())
        .onDrop(of: MobileBrowser.tabDropTypes, isTargeted: nil) { browser.acceptTabDrop($0) }
    }
}

// keeps the window scene's title and activation conditions on the page the window shows.
private struct SceneMetadataDriver: ViewModifier {
    @Environment(MobileBrowser.self) private var browser

    private struct Metadata: Equatable {
        var title: String
        var tabID: TabID?
    }

    func body(content: Content) -> some View {
        content.onChange(of: Metadata(title: browser.windowTitle, tabID: browser.activeTab?.id), initial: true) {
            browser.applySceneMetadata()
        }
    }
}

// a demo window frame turns off the host's own safe area, so the window takes the screen's safe area cropped to its
// frame, the way a real window there gets it.
private struct DemoWindowSafeArea: ViewModifier {
    @Environment(\.screenGeometry) private var screen
    @Environment(\.layoutDirection) private var layoutDirection
    var isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            let insets = screen.safeInsets
            let isRightToLeft = layoutDirection == .rightToLeft
            content.safeAreaPadding(EdgeInsets(
                top: insets.top,
                leading: isRightToLeft ? insets.right : insets.left,
                bottom: insets.bottom,
                trailing: isRightToLeft ? insets.left : insets.right
            ))
        } else {
            content
        }
    }
}

// picks light or dark status bar text for whatever sits under the status bar right now.
// a sheet answers for the status bar itself, so it hides it on the duo just as the browser does.
private struct HidesStatusBarOnDuo: ViewModifier {
    @Environment(\.duoPosture) private var posture
    @Environment(\.screenGeometry) private var screen

    func body(content: Content) -> some View { content.statusBarHidden(posture.hinge != .unknown && screen.isOnLargeDisplay) }
}

extension View {
    func hidesStatusBarOnDuo() -> some View { modifier(HidesStatusBarOnDuo()) }
}

private struct StatusBarStyleDriver: ViewModifier {
    @Environment(StatusBarAppearance.self) private var appearance
    @Environment(\.duoPosture) private var posture
    @Environment(\.screenGeometry) private var screen

    func body(content: Content) -> some View {
        let isDuo = posture.hinge != .unknown
        content
            .background(StatusBarStyleFollower())
            .onChange(of: isDuo && screen.isOnLargeDisplay, initial: true) { _, inner in appearance.isHidden = inner }
            .onChange(of: isDuo && screen.isOnLargeDisplay, initial: true) { _, inner in appearance.disablesVerticalBar = inner }
    }
}

// a view of its own, so following a bar swipe redraws this and nothing of the browser.
private struct StatusBarStyleFollower: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(StatusBarAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.duoPosture) private var posture

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: desiredStyle, initial: true) { _, style in appearance.style = style }
    }

    private var desiredStyle: UIStatusBarStyle {
        let theme = browser.theme(for: browser.presentation == .tabOverview ? browser.overviewSpaceID : browser.activeSpace?.id, in: colorScheme)
        // the duo's tabletop pose runs the page up under the status bar, just as a phone does.
        let pageUnderStatusBar = sizeClass == .compact || posture.pose == .tabletop
        if browser.commandBar == nil, browser.presentation == .page, pageUnderStatusBar {
            let tint = browser.topTint(followingBarSwipe: browser.usesPhoneBar)
            if let color = tint.dominant {
                return ThemeColor(color).luminance <= 0.55 ? .lightContent : .darkContent
            }
            // the strip keeps its colour until the page reports one, so the text keeps its style with it.
            if tint.holdsShownColor { return appearance.style }
        }
        return theme.isDarkSurface(for: colorScheme) ? .lightContent : .darkContent
    }
}

private extension View {
    func pageDialogs() -> some View { modifier(PageDialogPresenter()) }
}

// javascript alert, confirm and prompt, attributed to the site that asked.
private struct PageDialogPresenter: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    @State private var promptText = ""

    func body(content: Content) -> some View {
        // a page's dialog shows in one window only, the one in front when it was asked for.
        let pending = browser.pages.pendingDialog.flatMap { browser.services.dialogHost(for: $0.id) == browser.id ? $0 : nil }
        content.alert(
            title(for: pending?.dialog),
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending?.resume(.dismissed) } }
            ),
            presenting: pending
        ) { pending in
            switch pending.dialog {
            case .alert:
                Button("OK") { pending.resume(.confirmed) }
            case .confirm:
                Button("Cancel", role: .cancel) { pending.resume(.dismissed) }
                Button("OK") { pending.resume(.confirmed) }
            case .prompt(_, let defaultText, _):
                TextField("", text: $promptText).onAppear { promptText = defaultText }
                Button("Cancel", role: .cancel) { pending.resume(.dismissed) }
                Button("OK") { pending.resume(.text(promptText)) }
            }
        } message: { pending in
            switch pending.dialog {
            case .alert(let message, _), .confirm(let message, _), .prompt(let message, _, _):
                Text(message)
            }
        }
    }

    private func title(for dialog: PageDialog?) -> String {
        let host: String?
        switch dialog {
        case .alert(_, let value), .confirm(_, let value), .prompt(_, _, let value): host = value
        case nil: host = nil
        }
        return host.map { "\($0) says" } ?? "This page says"
    }
}

// hands the hosting window scene to code that needs it once, after the view is in a window.
private struct SceneReader: UIViewRepresentable {
    var onScene: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> SceneProbeView {
        let view = SceneProbeView()
        view.onScene = onScene
        return view
    }

    func updateUIView(_ uiView: SceneProbeView, context: Context) {}
}

final class SceneProbeView: UIView {
    var onScene: ((UIWindowScene?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, let onScene else { return }
        self.onScene = nil
        onScene(window.windowScene)
    }
}
