import AVFAudio
import AVFoundation
import AVKit
import Observation
import OSLog
import UIKit
import WebKit

// one window's camera control: the control the person chose, in the system's own overlay.
@MainActor
final class CameraControlCoordinator {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "CameraControl")

    private static let restingIndex = 1
    // looks two seconds apart.
    private static let unusableLimit = 5

    private struct Wish: Equatable {
        var isWanted = false
        var layout: CameraControlLayout?
        var activeTabID: TabID?
        // actions that do nothing for the page on screen; their icons stay in place but rest.
        var resting: Set<CameraControlAction> = []
    }

    private weak var browser: MobileBrowser?
    private weak var host: UIViewController?
    private let settings = CameraControlSettings.shared
    private let scroller = CameraControlScroller()

    private var session: CameraControlSession?
    private var interaction: AVCaptureEventInteraction?
    private var tabsPicker: AVCaptureIndexPicker?
    private var spacesPicker: AVCaptureIndexPicker?
    private var pageSlider: AVCaptureSlider?
    private var actionPickers: [CameraControlAction: AVCaptureIndexPicker] = [:]

    private var wish = Wish()
    private(set) var installed: CameraControlLayout?
    private var isSceneActive = false
    private var isArmed = false
    private var isOverlayUp = false
    private var lastUse = ContinuousClock.now
    private var lastSlide: ContinuousClock.Instant?
    // what each control reads right now, so writing a value back to one is never taken for a person moving it.
    private var shownTab = 0
    private var shownPercent = 0.0
    private var shownSpace = 0

    private var armTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var tabTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?

    // fixed for as long as the window is open, so the icons don't trade places while they are in use.
    private let lastUsedAtLaunch = CameraControlSettings.shared.lastAction

    init(browser: MobileBrowser, host: UIViewController) {
        self.browser = browser
        self.host = host
        observe()
    }

    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        if active { arm() } else { disarm() }
    }

    func noteTouch() {
        guard wish.isWanted else { return }
        arm()
    }

    func tearDown() {
        isSceneActive = false
        browser = nil
        armTask?.cancel()
        armTask = nil
        scroller.stop()
        disarm()
        tabTask?.cancel()
        settleTask?.cancel()
        if let interaction { host?.view.removeInteraction(interaction) }
    }

    // MARK: what the controls offer

    private func observe() {
        let next = withObservationTracking {
            currentWish()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        apply(next)
    }

    private func currentWish() -> Wish {
        guard let browser, settings.isSupported, settings.isEnabled, browser.isFrontWindow else { return Wish() }
        // the empty temporary space is a home drawn in the overview, and sliding through the spaces can stop on it.
        let isWanted = (browser.presentation == .page || browser.showsHome) && browser.commandBar == nil && !browser.isSettingsPresented
        let layout = currentLayout()
        let resting = Set(layout?.actions.map(\.action).filter { !applies($0) } ?? [])
        return Wish(isWanted: isWanted, layout: layout, activeTabID: browser.activeTab?.id, resting: resting)
    }

    private func currentLayout() -> CameraControlLayout? {
        guard let browser, let space = browser.activeSpace else { return nil }
        let configuration = settings.configuration
        var layout = CameraControlLayout(kind: configuration.kind, spaceID: space.id, tabs: [], spaces: [], actions: [])
        switch configuration.kind {
        case .page: break
        case .tabs:
            layout.tabs = browser.swipeOrder(in: space).compactMap { browser.store.tab($0) }.map { tab in
                CameraControlLayout.Item(id: tab.id, title: CameraControlLayout.title(tab.displayTitle, host: tab.url.host()))
            }
        case .spaces:
            layout.spaces = browser.spaces.map { CameraControlLayout.Item(id: $0.id, title: CameraControlLayout.title($0.name, host: nil)) }
        case .actions:
            layout.actions = configuration.offeredActions(limit: settings.controlLimit, lastUsed: lastUsedAtLaunch).map {
                CameraControlLayout.ActionItem(action: $0, symbol: configuration.symbol(for: $0))
            }
        }
        // a space of its own per layout only matters where the space's tabs are listed.
        if configuration.kind != .tabs { layout.spaceID = nil }
        return layout
    }

    // whether an action has anything to do for the page on screen.
    private func applies(_ action: CameraControlAction) -> Bool {
        guard let browser else { return false }
        switch action {
        case .newTab: return true
        case .tabOverview: return !browser.showsHome
        case .reopenTab: return !browser.store.recentlyClosedRecords.isEmpty
        default: break
        }
        guard let tab = browser.activeTab else { return false }
        if action == .closeTab { return true }
        guard let state = browser.pageState(for: tab.id), !StartPage.isInternal(state.url ?? tab.url) else { return false }
        let reading = ReadingActions(browser: browser, tab: tab)
        switch action {
        case .back: return state.canGoBack
        case .forward: return state.canGoForward
        case .reader: return reading.isReaderOpen || (reading.isWebPage && reading.readerBlocker == nil)
        case .readAloud: return reading.isWebPage && reading.readAloudBlocker == nil
        case .darkMode: return reading.darkModeHost != nil
        case .pin, .favorite: return browser.activeSpace?.isTemporary == false
        default: return true
        }
    }

    private func apply(_ next: Wish) {
        let becameWanted = next.isWanted && !wish.isWanted
        wish = next
        guard next.isWanted else {
            // the address bar and the overview are quick visits, and a camera that restarts after each one misses the
            // next press; watch() turns it off when the visit turns out long.
            if !settings.isEnabled || browser?.isFrontWindow != true { disarm() }
            return
        }
        // new controls would close an open overlay, so they wait for it to go.
        if !isOverlayUp, settleTask == nil { refreshControls() }
        for (action, picker) in actionPickers { picker.isEnabled = !next.resting.contains(action) }
        if becameWanted { arm() }
    }

    private func refreshControls() {
        guard let layout = wish.layout else { return }
        if layout == installed {
            showCurrentTab()
            showCurrentSpace()
        } else {
            install(layout)
        }
        showCurrentPercent()
    }

    private func install(_ layout: CameraControlLayout) {
        guard let browser else { return }
        installed = layout
        shownTab = layout.tabIndex(of: wish.activeTabID) ?? 0
        shownPercent = 0
        shownSpace = layout.spaces.firstIndex { $0.id == browser.activeSpace?.id } ?? 0
        tabsPicker = nil
        spacesPicker = nil
        pageSlider = nil
        actionPickers = [:]
        captureSession().install(makeControls(layout))
    }

    private func makeControls(_ layout: CameraControlLayout) -> [AVCaptureControl] {
        let kind = layout.kind
        switch kind {
        case .page:
            let slider = AVCaptureSlider(kind.title, symbolName: kind.symbol, in: 0...100, step: Float(1 / CameraControlTravel.stepsPerPercent))
            slider.localizedValueFormat = "%@%%"
            slider.prominentValues = [0, 25, 50, 75, 100]
            slider.setActionQueue(.main) { [weak self] value in
                MainActor.assumeIsolated { self?.pageMoved(to: value) }
            }
            pageSlider = slider
            return [slider]
        case .tabs:
            tabsPicker = makePicker(kind.title, kind.symbol, titles: layout.tabs.map(\.title), selected: shownTab) { $0.tabMoved(to: $1) }
            return tabsPicker.map { [$0] } ?? []
        case .spaces:
            spacesPicker = makePicker(kind.title, kind.symbol, titles: layout.spaces.map(\.title), selected: shownSpace) { $0.spaceMoved(to: $1) }
            return spacesPicker.map { [$0] } ?? []
        case .actions:
            return layout.actions.compactMap { item in
                let action = item.action
                // it rests in the middle, so a slide either way runs it.
                let titles = [action.title, "Slide to Run", action.title]
                let picker = makePicker(action.title, item.symbol, titles: titles, selected: Self.restingIndex) { $0.actionMoved(action, to: $1) }
                picker?.isEnabled = !wish.resting.contains(action)
                actionPickers[action] = picker
                return picker
            }
        }
    }

    private func makePicker(
        _ title: String, _ symbol: String, titles: [String], selected: Int, moved: @escaping @MainActor (CameraControlCoordinator, Int) -> Void
    ) -> AVCaptureIndexPicker? {
        guard !titles.isEmpty else { return nil }
        let picker = AVCaptureIndexPicker(title, symbolName: symbol, localizedIndexTitles: titles)
        picker.setActionQueue(.main) { [weak self] index in
            MainActor.assumeIsolated {
                if let self { moved(self, index) }
            }
        }
        picker.selectedIndex = selected
        return picker
    }

    private func captureSession() -> CameraControlSession {
        if let session { return session }
        let made = CameraControlSession { [weak self] in self?.overlayChanged(isUp: $0) }
        session = made
        return made
    }

    private func showCurrentTab() {
        guard let index = installed?.tabIndex(of: wish.activeTabID), index != shownTab else { return }
        shownTab = index
        tabsPicker?.selectedIndex = index
    }

    private func showCurrentSpace() {
        guard let browser else { return }
        guard let index = installed?.spaces.firstIndex(where: { $0.id == browser.activeSpace?.id }), index != shownSpace else { return }
        shownSpace = index
        spacesPicker?.selectedIndex = index
    }

    private func showCurrentPercent() {
        guard let browser else { return }
        let page = CameraControlScroller.page(in: browser)
        pageSlider?.isEnabled = page != nil
        guard let percent = page?.percent, percent != shownPercent else { return }
        shownPercent = percent
        pageSlider?.value = Float(percent)
    }

    // MARK: moving the controls

    func tabMoved(to index: Int) {
        guard let browser else { return }
        guard isUsable, let tabs = installed?.tabs, tabs.indices.contains(index), index != shownTab else { return }
        shownTab = index
        tabTask?.cancel()
        let id = tabs[index].id
        guard browser.store.tab(id) != nil, id != browser.activeTab?.id else { return }
        scroller.stop()
        // a page already in memory follows the finger; one that has to load waits until the finger rests on it.
        if browser.pages.existing(id) != nil {
            browser.selectWithoutAnimation(id)
            return
        }
        tabTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let browser = self?.browser, browser.store.tab(id) != nil else { return }
            browser.selectWithoutAnimation(id)
        }
    }

    func spaceMoved(to index: Int) {
        guard let browser else { return }
        guard isUsable, let spaces = installed?.spaces, spaces.indices.contains(index), index != shownSpace else { return }
        shownSpace = index
        tabTask?.cancel()
        let id = spaces[index].id
        guard browser.store.space(id) != nil, id != browser.activeSpace?.id else { return }
        scroller.stop()
        // as with tabs: a space whose page is in memory, or that has none, shows at once.
        let shown = browser.activeTabID(in: id)
        if shown.map({ browser.pages.existing($0) != nil }) ?? true {
            show(space: id)
            return
        }
        tabTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let browser = self.browser, browser.store.space(id) != nil else { return }
            show(space: id)
        }
    }

    private func show(space id: SpaceID) {
        guard let browser else { return }
        browser.captureActiveSnapshot()
        browser.switchSpaceWithoutAnimation(id)
        if browser.homeSpaceID == nil { browser.presentation = .page }
    }

    func pageMoved(to value: Float) {
        guard let browser else { return }
        let percent = CameraControlTravel.snapped(Double(value))
        guard isUsable, percent != shownPercent else { return }
        shownPercent = percent
        guard let page = CameraControlScroller.page(in: browser) else { return }
        scroller.scroll(page, toPercent: percent)
    }

    func actionMoved(_ action: CameraControlAction, to index: Int) {
        guard browser != nil, index != Self.restingIndex else { return }
        // a finger still sliding after the action ran keeps reporting, and one slide must not close two tabs.
        let isSameSlide = lastSlide.map { $0.duration(to: .now) < .milliseconds(800) } ?? false
        lastSlide = .now
        guard !isSameSlide else { return }
        settings.lastAction = action
        run(action)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.rest(action)
        }
    }

    // springs back to the middle, ready to be slid again.
    private func rest(_ action: CameraControlAction) {
        guard let picker = actionPickers[action], picker.selectedIndex != Self.restingIndex else { return }
        picker.selectedIndex = Self.restingIndex
    }

    // volume down arrives here too: ios reports it as the same button, and never says which control is showing. with a
    // single action there is no doubt which one is meant.
    func pressed() {
        if let actions = installed?.actions, actions.count == 1 {
            run(actions[0].action)
        } else {
            run(settings.configuration.press)
        }
    }

    func volumeUpPressed() { run(settings.configuration.volumeUp) }

    private func run(_ action: CameraControlAction?) {
        guard let action else { return }
        guard isUsable, applies(action) else {
            Self.logger.notice("\(action.rawValue, privacy: .public) has nothing to act on")
            return
        }
        Self.logger.notice("running \(action.rawValue, privacy: .public)")
        lastUse = .now
        perform(action)
    }

    private func overlayChanged(isUp: Bool) {
        Self.logger.notice("overlay \(isUp ? "up" : "down", privacy: .public)")
        lastUse = .now
        isOverlayUp = isUp
        settleTask?.cancel()
        settleTask = nil
        guard !isUp else {
            showCurrentTab()
            showCurrentSpace()
            showCurrentPercent()
            return
        }
        // an action's control is still springing back as the overlay goes.
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            settleTask = nil
            // the system comes back to the control it was left on; a fresh set opens on the first again.
            if installed?.kind == .actions, settings.configuration.firstAction != nil { installed = nil }
            if wish.isWanted { refreshControls() }
        }
    }

    private func perform(_ action: CameraControlAction) {
        guard let browser else { return }
        switch action {
        case .newTab:
            browser.beginNewTab()
            return
        case .tabOverview:
            browser.showTabOverview()
            return
        case .reopenTab:
            browser.reopenLastClosed()
            return
        default: break
        }
        guard let tab = browser.activeTab else { return }
        let live = browser.webTabForActive()
        let url = live?.state.url ?? tab.url
        let reading = ReadingActions(browser: browser, tab: tab)
        switch action {
        case .newTab, .tabOverview, .reopenTab: break
        case .reload:
            live?.webView.reload()
            browser.toasts.show("Reloading", symbol: "arrow.clockwise")
        case .back: live?.webView.goBack()
        case .forward: live?.webView.goForward()
        case .share: share(url)
        case .copyLink:
            UIPasteboard.general.url = url
            browser.toasts.show("Link Copied", symbol: "link")
        case .find: live?.webView.findInteraction?.presentFindNavigator(showingReplace: false)
        case .reader: reading.toggleReader()
        case .readAloud: reading.toggleReadAloud()
        case .darkMode: reading.toggleDarkMode()
        case .desktopSite: browser.toggleDesktopMode()
        case .favorite: browser.addToFavorites(tab.id)
        case .scrollToTop:
            guard let page = CameraControlScroller.page(in: browser) else { return }
            scroller.scroll(page, toPercent: 0)
        case .pin:
            browser.togglePin(tab.id)
            let isPinned = browser.store.tab(tab.id)?.section == .pinned
            browser.toasts.show(isPinned ? "Tab Pinned" : "Tab Unpinned", symbol: isPinned ? "pin.fill" : "pin.slash")
        case .closeTab: browser.close(tab.id)
        }
    }

    private func share(_ url: URL) {
        guard let host else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = host.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.maxY - 80, width: 1, height: 1)
        host.present(sheet, animated: true)
    }

    // MARK: the camera

    // whether the controls have the page to themselves.
    private var isUsable: Bool { browser != nil && wish.isWanted && host?.presentedViewController == nil }

    private var canArm: Bool {
        !Task.isCancelled && isUsable && isSceneActive
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    private func arm() {
        lastUse = .now
        guard !isArmed, armTask == nil, wish.isWanted, isSceneActive else { return }
        armTask = Task { [weak self] in
            // a sheet on its way out still counts as presented, and nothing says when it has gone.
            for _ in 0..<12 where self?.host?.presentedViewController != nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            await self?.startCamera()
            self?.armTask = nil
        }
    }

    private func startCamera() async {
        guard canArm else { return }
        guard await !isMediaInUse() else {
            Self.logger.notice("camera stays off: media is in use")
            return
        }
        guard canArm else { return }
        let session = captureSession()
        guard await session.start() else {
            Self.logger.error("the camera did not start")
            return
        }
        guard canArm else {
            session.stop()
            return
        }
        isArmed = true
        captureInteraction().isEnabled = true
        Self.logger.notice("camera on")
        watch()
    }

    private func disarm() {
        watchTask?.cancel()
        watchTask = nil
        guard isArmed else { return }
        isArmed = false
        interaction?.isEnabled = false
        session?.stop()
        Self.logger.notice("camera off")
        if isOverlayUp { overlayChanged(isUp: false) }
    }

    private func captureInteraction() -> AVCaptureEventInteraction {
        if let interaction { return interaction }
        AVCaptureEventInteraction.defaultCaptureSoundDisabled = true
        let made = AVCaptureEventInteraction { [weak self] event in
            if event.phase == .ended { self?.pressed() }
        } secondary: { [weak self] event in
            if event.phase == .ended { self?.volumeUpPressed() }
        }
        host?.view.addInteraction(made)
        interaction = made
        return made
    }

    // runs only while the camera does.
    private func watch() {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            var unusableTicks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                if isOverlayUp {
                    lastUse = .now
                    continue
                }
                let timeout = settings.configuration.idleMinutes
                let isStale = timeout > 0 && lastUse.duration(to: .now) > .seconds(timeout * 60)
                unusableTicks = isUsable ? 0 : unusableTicks + 1
                let isRunning = await session?.isRunning() == true
                guard !Task.isCancelled else { return }
                let isBusy = await isMediaInUse()
                guard !Task.isCancelled else { return }
                if isStale || isBusy || !isRunning || !isSceneActive || unusableTicks > Self.unusableLimit {
                    disarm()
                    return
                }
                if isUsable { showCurrentPercent() }
            }
        }
    }

    // a page may want the camera for itself, and the person may want the volume buttons back while something plays.
    private func isMediaInUse() async -> Bool {
        let pausesForAudio = settings.configuration.pausesForAudio
        if pausesForAudio, AVAudioSession.sharedInstance().isOtherAudioPlaying || ReaderCenter.shared.controller.isPlaying { return true }
        // the window can close while a page is being asked, so nothing here reaches for it again.
        guard let pages = browser?.pages else { return true }
        for webView in pages.liveTabs.map(\.webView) {
            guard !Task.isCancelled, browser != nil else { return true }
            if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return true }
            if pausesForAudio, await webView.requestMediaPlaybackState() == .playing { return true }
        }
        return false
    }
}
