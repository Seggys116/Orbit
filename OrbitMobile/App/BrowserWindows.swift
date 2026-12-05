import OSLog
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let windowLogger = Logger(subsystem: "com.orbit.browser", category: "BrowserWindows")

// what a window's scene session keeps so the window comes back as it was after a relaunch. it rides in the session's
// user info and in the scene's state restoration activity.
nonisolated struct BrowserWindowRestoration: Equatable {
    var followsSharedSelection: Bool
    var spaceID: SpaceID?
    var tabBySpace: [SpaceID: TabID]
    // the address the window showed, to find its page again when the tab itself is gone, as after a demo relaunch.
    var pageURL: URL?

    nonisolated private enum Key {
        static let mode = "OrbitWindowMode"
        static let space = "OrbitWindowSpace"
        static let tabs = "OrbitWindowTabs"
        static let page = "OrbitWindowPage"
        static let shared = "shared"
        static let independent = "independent"
    }

    var userInfo: [String: Any] {
        guard !followsSharedSelection else { return [Key.mode: Key.shared] }
        var info: [String: Any] = [Key.mode: Key.independent]
        if let spaceID { info[Key.space] = spaceID.uuidString }
        info[Key.tabs] = Dictionary(uniqueKeysWithValues: tabBySpace.map { ($0.key.uuidString, $0.value.uuidString) })
        if let pageURL { info[Key.page] = pageURL.absoluteString }
        return info
    }

    init(followsSharedSelection: Bool, spaceID: SpaceID?, tabBySpace: [SpaceID: TabID], pageURL: URL? = nil) {
        self.followsSharedSelection = followsSharedSelection
        self.spaceID = spaceID
        self.tabBySpace = tabBySpace
        self.pageURL = pageURL
    }

    init?(userInfo: [AnyHashable: Any]?) {
        guard let userInfo, let mode = userInfo[Key.mode] as? String else { return nil }
        switch mode {
        case Key.shared:
            self.init(followsSharedSelection: true, spaceID: nil, tabBySpace: [:])
        case Key.independent:
            let spaceID = (userInfo[Key.space] as? String).flatMap(UUID.init(uuidString:))
            var tabs: [SpaceID: TabID] = [:]
            for (space, tab) in userInfo[Key.tabs] as? [String: String] ?? [:] {
                guard let spaceID = UUID(uuidString: space), let tabID = UUID(uuidString: tab) else { continue }
                tabs[spaceID] = tabID
            }
            let pageURL = (userInfo[Key.page] as? String).flatMap(URL.init(string:))
            self.init(followsSharedSelection: false, spaceID: spaceID, tabBySpace: tabs, pageURL: pageURL)
        default:
            return nil
        }
    }

    init?(activity: NSUserActivity?) {
        guard let activity, activity.activityType == BrowserWindowRequest.activityType else { return nil }
        self.init(userInfo: activity.userInfo)
    }

    static func isRestoration(_ userInfo: [AnyHashable: Any]?) -> Bool { userInfo?[Key.mode] != nil }

    // the restoration's tab for the space it shows, before anything is checked against the store.
    var shownTabID: TabID? { spaceID.flatMap { tabBySpace[$0] } }
}

@MainActor
extension BrowserWindowRestoration {
    // without the spaces and tabs that have gone since it was saved, or that moved to another space or the archive.
    func resolved(in store: BrowserStore) -> BrowserWindowRestoration {
        guard !followsSharedSelection else { return self }
        var copy = self
        copy.spaceID = spaceID.flatMap { store.space($0)?.id }
        copy.tabBySpace = tabBySpace.filter { space, tabID in
            guard store.space(space) != nil, let tab = store.tab(tabID) else { return false }
            return tab.spaceID == space && tab.section != .archived
        }
        return copy
    }
}

// asks for another window: a plain new window in a space, or one showing a given tab.
nonisolated enum BrowserWindowRequest {
    static let activityType = "com.orbit.browser.window"
    // the target content of a plain new window: no open window prefers it, so the system makes a fresh one.
    static let newWindowTarget = "com.orbit.browser.window.new"

    nonisolated private enum Key {
        static let space = "spaceID"
        static let tab = "tabID"
    }

    case newWindow(spaceID: SpaceID?)
    case showTab(TabID)

    var activity: NSUserActivity {
        let activity = NSUserActivity(activityType: Self.activityType)
        switch self {
        case .newWindow(let spaceID):
            activity.title = "New Window"
            activity.targetContentIdentifier = Self.newWindowTarget
            if let spaceID { activity.addUserInfoEntries(from: [Key.space: spaceID.uuidString]) }
        case .showTab(let tabID):
            activity.title = "Open in New Window"
            activity.targetContentIdentifier = Self.target(for: tabID)
            activity.addUserInfoEntries(from: [Key.tab: tabID.uuidString])
        }
        return activity
    }

    init?(activity: NSUserActivity?) {
        guard let activity, activity.activityType == Self.activityType else { return nil }
        let info = activity.userInfo ?? [:]
        // a window's own restoration shares the activity type but asks for nothing.
        guard !BrowserWindowRestoration.isRestoration(info) else { return nil }
        if let tabID = (info[Key.tab] as? String).flatMap(UUID.init(uuidString:)) {
            self = .showTab(tabID)
        } else {
            self = .newWindow(spaceID: (info[Key.space] as? String).flatMap(UUID.init(uuidString:)))
        }
    }

    static func target(for tabID: TabID) -> String { tabID.uuidString }
}

extension OrbitServices {
    // ios can take the ability to open windows away and give it back, as when the iphone duo moves to its outer screen.
    func refreshWindowCapability() {
        for window in liveWindows { window.refreshWindowCapability() }
    }
}

extension MobileBrowser {
    func refreshWindowCapability() {
        let supported = UIApplication.shared.supportsMultipleScenes
        if canOpenNewWindows != supported { canOpenNewWindows = supported }
    }

    // a further window in the space this one shows, starting on a new tab of its own.
    func openNewWindow() {
        requestWindow(.newWindow(spaceID: activeSpace?.id))
    }

    // a further window showing this tab; the window it opens in takes the live page. a window already showing it comes
    // forward instead.
    func openInNewWindow(_ tabID: TabID) {
        guard store.tab(tabID) != nil else { return }
        requestWindow(.showTab(tabID))
    }

    // shows the tab here, as when it is dropped on this window or another window asks this one for it.
    func showTab(_ tabID: TabID) {
        guard let tab = store.tab(tabID), tab.section != .archived else { return }
        commandBar = nil
        select(tabID)
    }

    // shows the tab in another orbit window that is open already, on screen or kept by the system; false when there is
    // none.
    @discardableResult
    func showInOtherWindow(_ tabID: TabID) -> Bool {
        if let other = services.liveWindows.first(where: { $0 !== self }) {
            other.showTab(tabID)
            if let session = other.sceneSession { activate(session, with: nil) }
            return true
        }
        let kept = UIApplication.shared.openSessions.first { $0 !== sceneSession && $0.role == .windowApplication && $0.scene == nil }
        guard let kept else { return false }
        activate(kept, with: BrowserWindowRequest.showTab(tabID).activity)
        return true
    }

    func performWindowRequest(_ request: BrowserWindowRequest) {
        switch request {
        case .newWindow: beginNewTab()
        case .showTab(let tabID): showTab(tabID)
        }
    }

    private func requestWindow(_ request: BrowserWindowRequest) {
        refreshWindowCapability()
        guard canOpenNewWindows else {
            performWindowRequest(request)
            return
        }
        if case .showTab(let tabID) = request, bringForwardWindow(showing: tabID) { return }
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = windowScene
        let activation = UISceneSessionActivationRequest(role: .windowApplication, userActivity: request.activity, options: options)
        UIApplication.shared.activateSceneSession(for: activation) { @Sendable [weak self] error in
            let message = error.localizedDescription
            let unavailable = Self.isWindowUnavailable(error)
            windowLogger.error("window request failed: \(message, privacy: .public)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                services.refreshWindowCapability()
                // a window the system won't open here opens as a tab of this one instead.
                performWindowRequest(request)
                if !unavailable { toasts.show("Orbit couldn't open a new window", symbol: "exclamationmark.circle") }
            }
        }
    }

    nonisolated private static func isWindowUnavailable(_ error: any Error) -> Bool {
        guard let sceneError = error as? UISceneError else { return false }
        switch sceneError.code {
        case .multipleScenesNotSupported, .requestDenied: return true
        default: return false
        }
    }

    // a window that already shows the tab, on screen or kept by the system, comes forward instead of a further one.
    private func bringForwardWindow(showing tabID: TabID) -> Bool {
        if let other = services.liveWindows.first(where: { $0 !== self && $0.isDisplaying(tabID) }), let session = other.sceneSession {
            activate(session, with: nil)
            return true
        }
        let kept = UIApplication.shared.openSessions.first { session in
            session !== sceneSession && session.scene == nil && shownTab(in: session) == tabID
        }
        guard let kept else { return false }
        activate(kept, with: BrowserWindowRequest.showTab(tabID).activity)
        return true
    }

    private func shownTab(in session: UISceneSession) -> TabID? {
        let saved = BrowserWindowRestoration(activity: session.stateRestorationActivity) ?? BrowserWindowRestoration(userInfo: session.userInfo)
        guard let saved else { return nil }
        if saved.followsSharedSelection {
            return store.state.activeSpaceID.flatMap { store.state.activeTabBySpace[$0] }
        }
        return saved.shownTabID
    }

    private func activate(_ session: UISceneSession, with activity: NSUserActivity?) {
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = windowScene
        let request = UISceneSessionActivationRequest(session: session, userActivity: activity, options: options)
        UIApplication.shared.activateSceneSession(for: request) { @Sendable error in
            let message = error.localizedDescription
            windowLogger.error("window activation failed: \(message, privacy: .public)")
        }
    }

    // MARK: scene metadata

    // what the app switcher and the system's window lists call this window.
    var windowTitle: String {
        guard let tab = activeTab else { return "New Tab" }
        let live = pageState(for: tab.id)
        if let title = live?.title, !title.isEmpty { return title }
        let url = live?.url ?? tab.url
        if StartPage.isInternal(url) { return "New Tab" }
        if !tab.title.isEmpty { return tab.title }
        if let host = url.host(), !host.isEmpty { return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        return "New Tab"
    }

    // names the window after its page and lets a request for the tab it shows come back to it.
    func applySceneMetadata() {
        guard let windowScene else { return }
        let title = windowTitle
        if windowScene.title != title { windowScene.title = title }
        let conditions = UISceneActivationConditions()
        conditions.canActivateForTargetContentIdentifierPredicate = NSPredicate(format: "self != %@", BrowserWindowRequest.newWindowTarget)
        if let tabID = activeTab?.id {
            conditions.prefersToActivateForTargetContentIdentifierPredicate = NSPredicate(format: "self == %@", BrowserWindowRequest.target(for: tabID))
        } else {
            conditions.prefersToActivateForTargetContentIdentifierPredicate = NSPredicate(value: false)
        }
        windowScene.activationConditions = conditions
    }

    var restorationActivity: NSUserActivity {
        let activity = NSUserActivity(activityType: BrowserWindowRequest.activityType)
        activity.title = windowTitle
        activity.addUserInfoEntries(from: restoration.userInfo)
        if let tabID = activeTab?.id { activity.targetContentIdentifier = BrowserWindowRequest.target(for: tabID) }
        return activity
    }

    // MARK: drag and drop

    // a tab lifted out of a list: its address for other apps, and an activity the system opens or targets a window with.
    func dragItem(for tab: Tab) -> NSItemProvider {
        let url = pageState(for: tab.id)?.url ?? tab.url
        let provider = StartPage.isInternal(url) ? NSItemProvider() : NSItemProvider(object: url as NSURL)
        provider.registerObject(BrowserWindowRequest.showTab(tab.id).activity, visibility: .all)
        let title = pageState(for: tab.id)?.title ?? ""
        provider.suggestedName = title.isEmpty ? tab.displayTitle : title
        return provider
    }

    static var tabDropTypes: [UTType] {
        NSUserActivity.readableTypeIdentifiersForItemProvider.compactMap { UTType($0) }
    }

    // a tab dragged in from another orbit window shows here.
    func acceptTabDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSUserActivity.self) }) else { return false }
        _ = provider.loadObject(ofClass: NSUserActivity.self) { @Sendable [weak self] object, _ in
            guard let activity = object as? NSUserActivity, case .showTab(let tabID)? = BrowserWindowRequest(activity: activity) else { return }
            Task { @MainActor [weak self] in self?.showTab(tabID) }
        }
        return true
    }
}
