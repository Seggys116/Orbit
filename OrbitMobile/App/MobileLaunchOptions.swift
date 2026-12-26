import SwiftUI
import UIKit

// launch arguments for the demo build: `-OrbitDemo YES` boots fixtures on throwaway storage, and the other keys pose a
// scene so `simctl io screenshot` can capture any screen of the app without touching the device.
struct MobileLaunchOptions {
    enum Scene: String {
        case page
        case tabs
        case command
        case start
        case sidebar
        case collapsed
        case menu
        case temporary
        case settings
        // `-OrbitScene reader -OrbitPage URL`: the page, then its reader once the text has been extracted.
        case reader
        // `-OrbitScene boost -OrbitPage URL`: the page, then its Boost sheet once it has loaded.
        case boost
        // `-OrbitScene shortcuts -OrbitPage URL`: the page with the actions button's shortcuts raised, level with Share.
        case shortcuts
    }

    var isDemo: Bool
    var scene: Scene
    var appearance: ColorScheme?
    var spaceIndex: Int
    var pageURL: URL?
    var commandText: String
    var orientation: UIInterfaceOrientationMask?
    var pageFit: Bool?
    var pageFitIntelligence: Bool?
    // `-OrbitShowCutouts YES`: draws the camera, status cluster and fold over the window, for screenshots. demo builds only.
    var showsCutouts = false
    // `-OrbitCameraControl YES`: turns camera control on where the button does not exist, for its settings and its
    // journey. demo builds only.
    var posesCameraControl = false
    // `-OrbitHistory N`: starts with N visited pages, as a library in use has. demo builds only.
    var historyCount = 0
    // `-OrbitCutouts x,y,w,h;x,y,w,h`: the cut-outs the window reports, as with a live activity beside the island, which
    // the simulator cannot be made to show. demo builds only.
    var cutouts: [CGRect]?
    var journey: DemoJourney?
    // `-OrbitWindowFrame x,y,w,h` in screen points: the browser runs in a window of that frame, as beside another app
    // in split view, with the rest of the screen left to a plain stand-in. demo builds only.
    var windowFrame: CGRect?
    // `-OrbitSecondWindow URL`: once the first window is up, asks the system for a second orbit window on that page,
    // the way open in new window does, to see how the device places it. demo builds only.
    var secondWindowURL: URL?

    static func current(arguments: [String] = ProcessInfo.processInfo.arguments) -> MobileLaunchOptions {
        func value(_ key: String) -> String? {
            guard let index = arguments.firstIndex(of: "-" + key), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        func flag(_ key: String) -> Bool {
            switch value(key)?.lowercased() {
            case "yes", "1", "true": return true
            default: return false
            }
        }
        let isDemo = flag("OrbitDemo")
        return MobileLaunchOptions(
            isDemo: isDemo,
            scene: value("OrbitScene").flatMap(Scene.init(rawValue:)) ?? .page,
            appearance: value("OrbitAppearance").flatMap { $0 == "dark" ? .dark : $0 == "light" ? .light : nil },
            spaceIndex: value("OrbitSpace").flatMap(Int.init) ?? 0,
            pageURL: value("OrbitPage").flatMap(URL.init(string:)),
            commandText: value("OrbitCommandText") ?? "",
            orientation: value("OrbitOrientation").flatMap { $0 == "landscape" ? .landscapeRight : $0 == "landscape-left" ? .landscapeLeft : $0 == "portrait" ? .portrait : nil },
            pageFit: value("OrbitPageFit").map { ["yes", "1", "true", "on"].contains($0.lowercased()) },
            pageFitIntelligence: value("OrbitPageFitIntelligence").map { ["yes", "1", "true", "on"].contains($0.lowercased()) },
            showsCutouts: isDemo && flag("OrbitShowCutouts"),
            posesCameraControl: isDemo && flag("OrbitCameraControl"),
            historyCount: isDemo ? value("OrbitHistory").flatMap(Int.init) ?? 0 : 0,
            cutouts: isDemo ? value("OrbitCutouts").map { $0.split(separator: ";").compactMap { Self.frame(from: String($0)) } } : nil,
            journey: value("OrbitJourney").flatMap(DemoJourney.init(rawValue:)),
            windowFrame: isDemo ? value("OrbitWindowFrame").flatMap(Self.frame(from:)) : nil,
            secondWindowURL: isDemo ? value("OrbitSecondWindow").flatMap(URL.init(string:)) : nil
        )
    }

    func demoState() -> OrbitState { OrbitState.demo.withDemoNoteBody().withDemoBoostEdits() }

    nonisolated static func frame(from text: String) -> CGRect? {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4, let x = parts[0], let y = parts[1], let width = parts[2], let height = parts[3],
              width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // rotates the scene for a capture; simctl has no rotate command and the harness must not touch the host's input.
    @MainActor
    func applyOrientation(to scene: UIWindowScene?) {
        guard let orientation, let scene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { error in
            print("orbit: orientation request failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    func applyDemoScene(to browser: MobileBrowser) {
        let ordered = browser.spaces
        if ordered.indices.contains(spaceIndex) {
            browser.store.switchToSpace(ordered[spaceIndex].id)
            browser.overviewSpaceID = ordered[spaceIndex].id
        }
        var openedTabID: TabID?
        if let pageURL, let spaceID = browser.activeSpace?.id {
            openedTabID = browser.store.openTab(url: pageURL, in: spaceID)
        }
        switch scene {
        case .page, .menu:
            break
        case .shortcuts:
            browser.shortcutPull = 131
        case .reader:
            if let openedTabID {
                Task { @MainActor [weak browser] in await browser?.openReaderWhenReady(openedTabID) }
            }
        case .boost:
            if let openedTabID {
                Task { @MainActor [weak browser] in
                    try? await Task.sleep(for: .seconds(4))
                    guard let browser, let tab = browser.store.tab(openedTabID) else { return }
                    BoostCenter.shared.present(for: tab, in: browser)
                }
            }
        case .tabs:
            browser.presentation = .tabOverview
        case .command:
            if let spaceID = browser.activeSpace?.id {
                browser.commandBar = CommandBarRequest(target: .newTab(spaceID), initialText: commandText)
            }
        case .start:
            if let spaceID = browser.activeSpace?.id {
                _ = browser.store.openTab(url: StartPage.url, in: spaceID)
            }
        case .sidebar:
            browser.isSidebarPresented = true
        case .collapsed:
            browser.isSidebarCollapsed = true
        case .settings:
            browser.isSettingsPresented = true
        case .temporary:
            // the empty temporary space orbit opens into, with a page open on a mac for its continue strip.
            let id = browser.store.ensureTemporarySpace()
            browser.store.switchToSpace(id)
            browser.overviewSpaceID = id
            var state = browser.store.state
            state.devices.append(DevicePresence(
                name: "MacBook Pro",
                platform: .mac,
                activeURL: URL(string: "https://en.wikipedia.org/wiki/Orbit"),
                activeTitle: "Orbit - Wikipedia",
                lastActiveAt: Date().addingTimeInterval(-4 * 60)
            ))
            browser.store.state = state
        }
        if let secondWindowURL, let spaceID = browser.activeSpace?.id {
            let tabID = browser.store.openTab(url: secondWindowURL, in: spaceID, activate: false)
            Task { @MainActor [weak browser] in
                try? await Task.sleep(for: .seconds(4))
                // a second window kept from the last run shows the page instead of a third opening beside it.
                guard let browser, !browser.showInOtherWindow(tabID) else { return }
                browser.openInNewWindow(tabID)
            }
        }
        if let journey {
            Task { @MainActor [weak browser] in
                // the journey needs the window on screen; the first foreground scene gives its width.
                var scene: UIWindowScene?
                while scene == nil {
                    scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
                    if scene == nil { try? await Task.sleep(for: .milliseconds(100)) }
                }
                guard let browser, let scene else { return }
                await journey.run(on: browser, width: scene.effectiveGeometry.coordinateSpace.bounds.width)
            }
        }
    }
}

// the full-screen window behind a demo window frame: it stands for the other app in split view, and its geometry is
// the screen's, which the browser's window crops to its own frame.
final class DemoScreenWindow: UIWindow {
    static func reference(for window: UIWindow) -> DemoScreenWindow? {
        guard !(window is DemoScreenWindow) else { return nil }
        return window.windowScene?.windows.lazy.compactMap { $0 as? DemoScreenWindow }.first
    }

    static func make(in scene: UIWindowScene) -> DemoScreenWindow {
        let window = DemoScreenWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemGray4
        window.rootViewController = controller
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue - 1)
        window.isHidden = false
        return window
    }

    // the browser's window frame inside the screen as it is now; a frame that no longer fits after a rotation is cut
    // to the screen.
    static func clamp(_ frame: CGRect, to bounds: CGRect) -> CGRect {
        let inside = frame.intersection(bounds)
        return inside.isNull || inside.width < 1 || inside.height < 1 ? bounds : inside
    }
}
