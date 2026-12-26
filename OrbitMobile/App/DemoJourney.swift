import SwiftUI

// scripted interaction journeys for the demo build: they drive the same gesture state a finger writes, at display
// rate, so `simctl io recordVideo` can capture how a flow really animates without any input from the host.
enum DemoJourney: String {
    case swipeTabs = "swipe-tabs"
    case overview
    case command
    case sidebar
    case spaces
    case collapseSidebar = "collapse-sidebar"
    case swipeNewTab = "swipe-new-tab"
    case swipeTabsRapid = "swipe-tabs-rapid"
    case shortcuts
    case measureSwitching = "measure-switching"
    // `-OrbitCameraControl YES -OrbitJourney camera-control`: moves the controls the way the hardware button reports it.
    case cameraControl = "camera-control"

    @MainActor
    func run(on browser: MobileBrowser, width: CGFloat) async {
        try? await Task.sleep(for: .seconds(3))
        switch self {
        case .swipeTabs:
            for _ in 0..<3 {
                await drag(from: 0, to: -width * 0.55, duration: 0.32) { browser.barSwipeOffset = $0 }
                browser.commitBarSwipe(toward: 1)
                try? await Task.sleep(for: .seconds(1.2))
            }
            await drag(from: 0, to: width * 0.2, duration: 0.2) { browser.barSwipeOffset = $0 }
            browser.cancelBarSwipe()
            try? await Task.sleep(for: .seconds(1))
            await drag(from: 0, to: width * 0.6, duration: 0.3) { browser.barSwipeOffset = $0 }
            browser.commitBarSwipe(toward: -1)
        case .overview:
            await drag(from: 0, to: 0.3, duration: 0.25) { browser.overviewPullProgress = $0 }
            browser.cancelOverviewPull()
            try? await Task.sleep(for: .seconds(1))
            await drag(from: 0, to: 0.65, duration: 0.35) { browser.overviewPullProgress = $0 }
            browser.commitOverviewPull()
            try? await Task.sleep(for: .seconds(1.6))
            if let space = browser.activeSpace, let pick = space.today.dropFirst().first {
                browser.select(pick)
            }
        case .command:
            browser.beginEditingAddress()
            try? await Task.sleep(for: .seconds(2))
            browser.commandBar = nil
            try? await Task.sleep(for: .seconds(1))
            browser.beginNewTab()
        case .sidebar:
            await drag(from: 0, to: 0.7, duration: 0.3) { browser.sidebarRevealProgress = $0 }
            browser.commitSidebarReveal(open: true)
            try? await Task.sleep(for: .seconds(1.4))
            if let space = browser.activeSpace, let pick = space.today.dropFirst().first {
                browser.select(pick)
            }
            try? await Task.sleep(for: .seconds(1.2))
            browser.commitSidebarReveal(open: false)
        case .spaces:
            browser.showTabOverview()
            try? await Task.sleep(for: .seconds(1.2))
            browser.stepSpace(by: 1)
            try? await Task.sleep(for: .seconds(1.2))
            browser.stepSpace(by: 1)
            try? await Task.sleep(for: .seconds(1.2))
            browser.dismissTabOverview()
        case .swipeNewTab:
            // from the space's last tab, a swipe forward opens a new tab.
            if let space = browser.activeSpace, let last = browser.swipeOrder(in: space).last {
                browser.selectWithoutAnimation(last)
            }
            try? await Task.sleep(for: .seconds(2))
            await drag(from: 0, to: -width * 0.55, duration: 0.4) { browser.barSwipeOffset = $0 }
            browser.commitBarSwipe(toward: 1)
        case .swipeTabsRapid:
            // `-OrbitNeighbourPage URL` opens that page next to the shown one first, to swipe between the two.
            if let neighbour = UserDefaults.standard.string(forKey: "OrbitNeighbourPage").flatMap(URL.init(string:)),
               let space = browser.activeSpace, let shown = browser.activeTab?.id {
                _ = browser.store.openTab(url: neighbour, in: space.id)
                browser.selectWithoutAnimation(shown)
                try? await Task.sleep(for: .seconds(1))
            }
            // quick flicks to the next tab and back again, each starting as soon as the last one has landed.
            for round in 0..<6 {
                let forward = round.isMultiple(of: 2)
                await drag(from: 0, to: (forward ? -width : width) * 0.45, duration: 0.14) { browser.barSwipeOffset = $0 }
                browser.commitBarSwipe(toward: forward ? 1 : -1, velocity: forward ? -1400 : 1400)
                try? await Task.sleep(for: .seconds(0.45))
            }
        case .measureSwitching:
            await SwitchingBenchmark.run(on: browser)
        case .shortcuts:
            // up through reload, share, copy link and find on page, each held for a moment, then back down to cancel.
            var travel: CGFloat = 0
            for target: CGFloat in [65, 131, 197, 263] {
                await drag(from: travel, to: target, duration: 0.45) { browser.shortcutPull = $0 }
                travel = target
                try? await Task.sleep(for: .seconds(1))
            }
            await drag(from: travel, to: 10, duration: 0.4) { browser.shortcutPull = $0 }
            withAnimation(MobileMotion.morph) { browser.shortcutPull = nil }
        case .cameraControl:
            guard let control = browser.cameraControl else { return }
            try? await Task.sleep(for: .seconds(4))
            await drag(from: 0, to: 60, duration: 1.2) { control.pageMoved(to: Float($0)) }
            try? await Task.sleep(for: .seconds(3))
            await drag(from: 60, to: 20, duration: 1.2) { control.pageMoved(to: Float($0)) }
            try? await Task.sleep(for: .seconds(3))
            let settings = CameraControlSettings.shared
            settings.configuration.kind = .tabs
            try? await Task.sleep(for: .seconds(1))
            if let layout = control.installed, let index = layout.tabIndex(of: browser.activeTab?.id) {
                control.tabMoved(to: index > 0 ? index - 1 : index + 1)
                try? await Task.sleep(for: .seconds(3))
                control.tabMoved(to: index)
                try? await Task.sleep(for: .seconds(3))
            }
            settings.configuration.kind = .actions
            try? await Task.sleep(for: .seconds(1))
            control.actionMoved(.copyLink, to: 2)
            try? await Task.sleep(for: .seconds(4))
            control.actionMoved(.reload, to: 0)
        case .collapseSidebar:
            withAnimation(MobileMotion.standard) { browser.isSidebarCollapsed = true }
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(MobileMotion.standard) { browser.isSidebarCollapsed = false }
        }
    }

    // moves a value the way a finger would: eased, sixty steps a second.
    @MainActor
    private func drag(from start: CGFloat, to end: CGFloat, duration: Double, apply: (CGFloat) -> Void) async {
        let steps = max(Int(duration * 60), 1)
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let eased = 1 - pow(1 - t, 2)
            apply(start + (end - start) * CGFloat(eased))
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}
