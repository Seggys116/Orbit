import AppKit

@MainActor
enum MainMenuBuilder {

    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(orbitMenuItem())
        main.addItem(fileMenuItem())
        main.addItem(editMenuItem())
        main.addItem(viewMenuItem())
        main.addItem(spacesMenuItem())
        main.addItem(tabsMenuItem())
        main.addItem(archiveMenuItem())
        main.addItem(extensionsMenuItem())
        main.addItem(windowMenuItem())
        main.addItem(helpMenuItem())
        return main
    }

    // MARK: Orbit

    private static func orbitMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Orbit")
        menu.addItem(ClosureMenuItem(title: "About Orbit") { SettingsWindowController.show(pane: .general) })
        menu.addItem(.separator())
        menu.addItem(command("Settings…", .openSettings))
        menu.addItem(command("Set as Default Browser", .setAsDefaultBrowser) { !DefaultBrowserStatus.isDefault })
        menu.addItem(.separator())
        menu.addItem(ImportSubmenuController.shared.menuItem())
        menu.addItem(.separator())
        menu.addItem(servicesMenuItem())
        menu.addItem(.separator())
        menu.addItem(command("Hide Orbit", .hideOrbit))
        menu.addItem(command("Hide Others", .hideOthers))
        menu.addItem(ClosureMenuItem(title: "Show All") { NSApp.unhideAllApplications(nil) })
        menu.addItem(.separator())
        menu.addItem(command("Quit Orbit", .quit))
        item.submenu = menu
        return item
    }

    private static func servicesMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Services")
        item.submenu = menu
        NSApp.servicesMenu = menu
        return item
    }

    // MARK: File

    private static func fileMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "File")
        menu.addItem(command("New Tab", .newTabCommandBar))
        menu.addItem(command("New Window", .newWindow))
        menu.addItem(command("New Incognito Window", .newIncognitoWindow))
        menu.addItem(command("New Little Orbit", .newLittleOrbit))
        menu.addItem(command("Open Tab in Little Orbit", .openTabInLittleOrbit) { hasActiveTab })
        menu.addItem(command("Reopen Last Closed Tab", .reopenLastClosedTab))
        menu.addItem(.separator())
        menu.addItem(command("Open Command Bar", .addressBarCommandBar))
        menu.addItem(.separator())
        menu.addItem(command("New Boost", .newBoost) { activeHost != nil })
        menu.addItem(command("Edit Boost", .editBoost) { hostHasBoosts })
        menu.addItem(command("New Note", .newNote))
        menu.addItem(command("New Note (in Split)", .newNoteInSplitView))
        menu.addItem(command("New Easel", .newEasel))
        menu.addItem(.separator())
        menu.addItem(command("Close Tab / Window", .closeTabOrWindow))
        menu.addItem(.separator())
        menu.addItem(command("Share…", .shareCurrentPage) { canShareActivePage })
        menu.addItem(command("Capture…", .screenCaptureRegion) { hasActiveTab })
        menu.addItem(command("Capture Full Page", .captureFullPage) { hasActiveTab })
        menu.addItem(command("Save Page As…", .savePageAs))
        menu.addItem(command("Print…", .printPage))
        item.submenu = menu
        return item
    }

    // MARK: Edit

    private static func editMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(redo)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(command("Copy URL", .copyURL))
        menu.addItem(command("Copy URL as Markdown", .copyURLAsMarkdown))
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(command("Paste and Match Style", .pasteAndMatchStyle))
        menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        menu.addItem(findMenuItem())
        menu.addItem(StandardEditSubmenus.spellingAndGrammarMenuItem())
        menu.addItem(StandardEditSubmenus.substitutionsMenuItem())
        menu.addItem(StandardEditSubmenus.transformationsMenuItem())
        menu.addItem(StandardEditSubmenus.speechMenuItem())
        menu.addItem(StandardEditSubmenus.formatMenuItem())
        item.submenu = menu
        return item
    }

    // ShortcutRefreshingMenu: Find and Replace's target is nil so a Note editor handles it, so validateMenuItem(_:) cannot refresh its binding.
    private static func findMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        let menu = ShortcutRefreshingMenu(title: "Find")
        menu.addItem(command("Find or Ask", .findOnPage))
        menu.addItem(TextFinderMenuItem(
            title: "Find and Replace",
            action: #selector(NSResponder.performTextFinderAction(_:)),
            tag: .showReplaceInterface,
            command: .findAndReplace
        ))
        menu.addItem(command("Find Next", .findNext))
        menu.addItem(command("Find Previous", .findPrevious))
        menu.addItem(command("Jump to Selection", .jumpToSelection))
        item.submenu = menu
        return item
    }

    // MARK: View

    private static func viewMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "View")
        menu.addItem(appearanceMenuItem())
        menu.addItem(.separator())
        menu.addItem(command("Show/Hide Sidebar", .toggleSidebar))
        menu.addItem(ToolbarVisibilityMenuItem())
        menu.addItem(command("Expand Pinned Section", .expandPinnedSection) { hasActiveSpace })
        menu.addItem(command("Collapse Pinned Section", .collapsePinnedSection) { hasActiveSpace })
        menu.addItem(.separator())
        menu.addItem(command("Stop", .stopLoading))
        menu.addItem(command("Reload", .refresh))
        menu.addItem(command("Hard Refresh", .hardRefresh))
        menu.addItem(command("Clear Cookies and Refresh", .clearCookiesAndRefresh) { hasLiveWebContents })
        menu.addItem(command("Clear Cache for This Site and Refresh", .clearCacheAndRefresh) { hasLiveWebContents && hasEngine })
        menu.addItem(.separator())
        menu.addItem(command("Show Reader", .readerMode, isAvailable: { hasLiveWebContents }, dynamicTitle: {
            activeReaderIsPresented ? "Hide Reader" : "Show Reader"
        }))
        menu.addItem(command("Read Aloud", .readAloud, isAvailable: { hasLiveWebContents }, dynamicTitle: {
            activeReaderIsReadingAloud ? "Stop Reading Aloud" : "Read Aloud"
        }))
        menu.addItem(command("Toggle Dark Mode for This Site", .toggleSiteDarkMode, isAvailable: { activeTabSupportsDarkMode }, dynamicTitle: {
            activeTabIsDark ? "Turn Off Dark Mode for This Site" : "Turn On Dark Mode for This Site"
        }))
        menu.addItem(.separator())
        menu.addItem(command("Add Split", .addSplit))
        menu.addItem(SplitMenuController.shared.menuItem())
        menu.addItem(command("Close Split", .closeSplit))
        menu.addItem(command("Separate Page from Split View", .separateFromSplitView) { activeTabIsInASplit })
        menu.addItem(command("Expand Current Split", .expandCurrentSplit) { activeTabIsInASplit })
        menu.addItem(.separator())
        menu.addItem(command("Actual Size", .resetZoom))
        menu.addItem(command("Zoom In", .zoomIn))
        menu.addItem(command("Zoom Out", .zoomOut))
        menu.addItem(.separator())
        menu.addItem(developerMenuItem())
        menu.addItem(.separator())
        menu.addItem(command("Toggle Full Screen", .toggleFullScreen))
        item.submenu = menu
        return item
    }

    private static func appearanceMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Appearance")
        menu.addItem(NSMenuItem(title: AppearanceSettings.captionTitle, action: nil, keyEquivalent: ""))
        for appearance in AppearanceSettings.Appearance.allCases {
            menu.addItem(AppearanceMenuItem(appearance))
        }
        item.submenu = menu
        return item
    }

    private static func developerMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Developer", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Developer")
        menu.addItem(command("View Source", .viewSource))
        menu.addItem(command("Inspect Element", .inspectElement))
        menu.addItem(command("JavaScript Console", .javaScriptConsole))
        menu.addItem(command("Toggle Developer Mode", .toggleDeveloperMode))
        menu.addItem(command("Toggle Device Toolbar", .toggleDeviceToolbar))
        item.submenu = menu
        return item
    }

    // MARK: Spaces

    private static func spacesMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Spaces")
        menu.addItem(command("New Space…", .newSpace))
        menu.addItem(command("Edit Theme…", .editSpaceTheme) { hasActiveSpace })
        menu.addItem(command("Rename Space", .renameSpace) { hasActiveSpace })
        menu.addItem(ClosureMenuItem(title: "Change Profile") {
            SettingsWindowController.show(pane: .profiles)
        })
        menu.addItem(.separator())
        menu.addItem(command("Next Space", .nextSpace))
        menu.addItem(command("Previous Space", .previousSpace))
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Manage Spaces…") {
            AppEnvironment.openLibraryInFrontmostWindow(section: .spaces)
        })
        item.submenu = menu
        return item
    }

    // MARK: Tabs

    private static func tabsMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Tabs")
        menu.addItem(command("New Tab", .newTabCommandBar))
        menu.addItem(command("Ask ChatGPT", .askChatGPTCommandBar))
        menu.addItem(JoinMeetingMenuItem { url in
            let env = AppEnvironment.processRoot
            guard let spaceID = env.activeSpace?.id else { return }
            _ = env.openTab(url: url, in: spaceID)
        })
        menu.addItem(command("Pin / Unpin Current Tab", .pinUnpinTab))
        menu.addItem(command("New Folder…", .newFolder) { hasActiveSpace })
        menu.addItem(command("Duplicate", .duplicateTab) { hasActiveTab })
        menu.addItem(command("Rename Current Item", .renameCurrentItem) { activeTabIsPinned })
        menu.addItem(command("Collapse All Folders", .collapseAllFolders) { activeSpaceHasFolders })
        menu.addItem(command("Expand All Folders", .expandAllFolders) { activeSpaceHasFolders })
        menu.addItem(.separator())
        menu.addItem(command("Next Tab", .nextTab))
        menu.addItem(command("Previous Tab", .previousTab))
        menu.addItem(command("Cycle Recent Tabs", .cycleRecentTabs))
        menu.addItem(command("Reveal Tab in Sidebar", .revealTabInSidebar) { hasRenderedActiveTab || env.topTabStyle != nil })
        menu.addItem(.separator())
        menu.addItem(command("Clear All Today Tabs", .clearTodayTabs))
        menu.addItem(command("Reset Tab to Original URL", .resetTabToOriginalURL) { activeTabHasSomethingToResetTo })
        item.submenu = menu
        return item
    }

    // MARK: Archive

    private static func archiveMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Archive")
        menu.addItem(command("Go Back", .goBack))
        menu.addItem(command("Go Forward", .goForward))
        menu.addItem(.separator())
        menu.addItem(command("View History", .history))
        menu.addItem(command("Show Archived Tabs", .archivedTabs))
        menu.addItem(command("Clear Archive", .clearArchive) { hasArchivedTabs })
        menu.addItem(.separator())
        menu.addItem(ImportSubmenuController.shared.menuItem())
        item.submenu = menu
        return item
    }

    // MARK: Extensions

    private static func extensionsMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Extensions")
        menu.addItem(ClosureMenuItem(title: "Add Extension…") {
            SettingsWindowController.show(pane: .extensions, focusing: .extensionInstallField)
        })
        menu.addItem(ClosureMenuItem(title: "Manage Extensions…") {
            SettingsWindowController.show(pane: .extensions)
        })
        item.submenu = menu
        return item
    }

    // MARK: Window

    private static func windowMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Window")
        menu.addItem(command("Minimize", .minimize))
        menu.addItem(ClosureMenuItem(title: "Zoom") { NSApp.keyWindow?.zoom(nil) })
        menu.addItem(.separator())
        menu.addItem(command("View Library", .library))
        menu.addItem(command("View Downloads", .downloads))
        menu.addItem(command("View Easels & Notes", .easelsAndNotesLibrary))
        menu.addItem(command("View Media", .mediaLibrary))
        menu.addItem(command("View Boosts", .boostsLibrary))
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Bring All to Front") { NSApp.arrangeInFront(nil) })
        NSApp.windowsMenu = menu
        item.submenu = menu
        return item
    }

    // MARK: Help

    private static func helpMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Help")
        menu.addItem(ClosureMenuItem(title: "Keybinds") { SettingsWindowController.show(pane: .shortcuts) })
        menu.addItem(ClosureMenuItem(title: "About Orbit") { SettingsWindowController.show(pane: .general) })
        menu.addItem(ClosureMenuItem(title: "Restore Data") { RestoreDataWindowController.show() })
        menu.addItem(.separator())
        menu.addItem(troubleshootingMenuItem())
        NSApp.helpMenu = menu
        item.submenu = menu
        return item
    }

    private static func troubleshootingMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        item.title = "Troubleshooting"
        let menu = NSMenu(title: "Troubleshooting")
        menu.addItem(ClosureMenuItem(title: "Open Task Manager") { TaskManagerWindowController.show() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Reveal Orbit Data") {
            TroubleshootingMenuActions.revealOrbitData(env: AppEnvironment.frontmost)
        })
        menu.addItem(ClosureMenuItem(title: "Copy Orbit Info") {
            TroubleshootingMenuActions.copyOrbitInfo(env: AppEnvironment.frontmost)
        })
        item.submenu = menu
        return item
    }

    // MARK: Helper

    private static func command(
        _ title: String,
        _ id: ShortcutCommandID,
        isAvailable: @escaping () -> Bool = { true },
        dynamicTitle: (() -> String)? = nil
    ) -> NSMenuItem {
        CommandMenuItem(title: title, command: id, isAvailable: isAvailable, dynamicTitle: dynamicTitle)
    }

    // MARK: Availability

    // Predicates read AppEnvironment.frontmost, as dispatch does; .shared could grey a row by a document the user isn't viewing.

    private static var env: AppEnvironment { .frontmost }

    private static var hasActiveTab: Bool { env.activeTabID != nil }

    private static var hasActiveSpace: Bool { env.activeSpace != nil }

    private static var hasEngine: Bool { env.engine != nil }

    private static var hasLiveWebContents: Bool {
        guard let tabID = env.activeTabID else { return false }
        return env.webContents[tabID] != nil
    }

    private static var activeReaderIsPresented: Bool {
        env.readerTargetTabID.flatMap { ReaderCoordinator.shared.session(for: $0) }?.isPresented == true
    }

    private static var activeReaderIsReadingAloud: Bool {
        env.readerTargetTabID.flatMap { ReaderCoordinator.shared.session(for: $0) }?.isReadingAloud == true
    }

    private static var activeTabSupportsDarkMode: Bool {
        env.readerTargetTabID.flatMap { env.tab($0)?.url }.flatMap(SiteDarkModeStore.hostKey(for:)) != nil
    }

    private static var activeTabIsDark: Bool {
        guard let tabID = env.readerTargetTabID else { return false }
        let privateSession = env.webContents[tabID].map { !$0.session.isPersistent } ?? false
        return SiteDarkModeRuntime.isActive(for: env.tab(tabID)?.url, privateSession: privateSession)
    }

    private static var hasRenderedActiveTab: Bool {
        guard let spaceID = env.activeSpace?.id else { return false }
        return env.activeTab(in: spaceID) != nil
    }

    private static var activeTabIsPinned: Bool {
        env.activeTabID.flatMap { env.tab($0) }?.section == .pinned
    }

    @MainActor
    private final class SplitMenuController: NSObject, NSMenuDelegate {
        static let shared = SplitMenuController()

        func menuItem() -> NSMenuItem {
            let item = NSMenuItem(title: "Split View", action: nil, keyEquivalent: "")
            let menu = NSMenu(title: item.title)
            menu.delegate = self
            item.submenu = menu
            return item
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let environment = AppEnvironment.frontmost
            guard let tab = environment.activeTab else { return }
            append(SplitLayoutOption.menuEntries(forPaneOf: tab, in: environment), to: menu)
            guard let group = environment.splitGroup(for: tab.id) else { return }
            menu.addItem(.separator())
            for direction in SplitEdge.allCases {
                let title = "Focus " + (direction == .top ? "Up" : direction == .bottom ? "Down" : direction.label)
                let enabled = group.layout?.neighbor(of: tab.id, toward: direction) != nil
                menu.addItem(ClosureMenuItem(title: title, enabled: enabled) {
                    environment.focusSplitPane(toward: direction)
                })
            }
        }

        private func append(_ entries: [OrbitContextMenuEntry], to menu: NSMenu) {
            for entry in entries {
                switch entry {
                case .divider: menu.addItem(.separator())
                case .section(_, _, let items): append(items, to: menu)
                case .item(let item):
                    if let children = item.submenu {
                        let parent = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                        let submenu = NSMenu(title: item.title)
                        append(children, to: submenu)
                        parent.submenu = submenu
                        menu.addItem(parent)
                    } else if let action = item.action {
                        menu.addItem(ClosureMenuItem(title: item.title, enabled: item.isEnabled, handler: action))
                    }
                }
            }
        }
    }

    private static var activeTabIsInASplit: Bool {
        guard let tabID = env.activeTabID else { return false }
        return env.splitGroup(for: tabID) != nil
    }

    private static var activeTabHasSomethingToResetTo: Bool {
        guard let tabID = env.activeTabID, let tab = env.tab(tabID) else { return false }
        guard let origin = tab.pinnedURL else { return false }
        return origin != tab.url
    }

    private static var activeSpaceHasFolders: Bool {
        guard let spaceID = env.activeSpace?.id else { return false }
        return env.pinnedNodes(in: spaceID).contains { node in
            if case .folder = node { return true }
            return false
        }
    }

    private static var hasArchivedTabs: Bool { !env.archivedTabs().isEmpty }

    private static var activeHost: String? {
        guard let host = env.activeTab?.url.host(), !host.isEmpty else { return nil }
        return host
    }

    private static var hostHasBoosts: Bool {
        guard let host = activeHost else { return false }
        return !env.boostStore.boosts(forHost: host).isEmpty
    }

    private static var canShareActivePage: Bool {
        guard let url = env.activeTab?.url else { return false }
        switch OrbitScheme.parse(url) {
        case .newTab, .note, .easel: return false
        case .viewSource, .web: return true
        }
    }
}

/// Keeps Orbit's menu bar installed. The SwiftUI `App` that hosts the Settings scene builds its own
/// stock menu (View, Window, Help) and installs it whenever its lifecycle decides to, which can land
/// after `applicationDidFinishLaunching` or when another scene activates. A single assignment at
/// launch therefore loses that race at random; this puts Orbit's menu back whenever it is replaced.
@MainActor
final class MainMenuKeeper {
    static let shared = MainMenuKeeper()

    private(set) var menu: NSMenu?
    /// The rows Orbit installed, in order. SwiftUI can edit the installed menu in place instead of swapping it, which an identity check on the menu cannot see.
    private var installedItems: [NSMenuItem] = []
    private var observation: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []

    private init() {}

    /// The same menu object is kept for the life of the process: its items (Import, Services, Window)
    /// belong to one menu at a time, so rebuilding would trip over items still attached to the old one.
    func install(_ menu: NSMenu) {
        self.menu = menu
        installedItems = menu.items
        restoreIfReplaced()
        guard observation == nil else { return }

        observation = NSApp.observe(\.mainMenu, options: [.new]) { [weak self] _, _ in
            // Deferred: SwiftUI assigns its menu from inside its own update pass, and setting the
            // menu again from within that call can be overwritten by the rest of the pass.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.restoreIfReplaced() } }
        }

        let center = NotificationCenter.default
        // didUpdate fires after every event the app handles, so a menu swapped or edited during any event is put back before the next one.
        // A long-running session is where this matters: the stock menu can arrive hours after launch, with no activation to prompt a check.
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didUpdateNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didBecomeKeyNotification,
            NSMenu.didBeginTrackingNotification,
        ]
        notificationTokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreIfReplaced() }
            }
        }
    }

    /// True while the installed menu is the app's menu and still holds exactly the rows Orbit put in it.
    var isIntact: Bool {
        guard let menu, NSApp.mainMenu === menu else { return false }
        return holdsInstalledItems(menu)
    }

    private func holdsInstalledItems(_ menu: NSMenu) -> Bool {
        menu.numberOfItems == installedItems.count
            && installedItems.indices.allSatisfy { menu.item(at: $0) === installedItems[$0] }
    }

    func restoreIfReplaced() {
        guard let menu, !isIntact else { return }
        if !holdsInstalledItems(menu) {
            menu.removeAllItems()
            for item in installedItems { menu.addItem(item) }
        }
        if NSApp.mainMenu !== menu { NSApp.mainMenu = menu }
    }
}
