// the sidebar hidden and revealed over the page: a click on anything in the floating panel must stay in the panel, never reach the page behind it

import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
// Excluded on GitHub-hosted runners: hosts a real window, which needs the app open.
final class HoverPanelClickThroughTests: XCTestCase {

    private final class EngineStandInView: NSView {
        var mouseDowns = 0
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { mouseDowns += 1 }
    }

    private struct EngineStandInRepresentable: NSViewRepresentable {
        let view: EngineStandInView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    private final class StandInWebContents: NSObject, WebContents {
        let id = UUID()
        let session: EngineSession
        weak var delegate: WebContentsDelegate?
        var navigationState: NavigationState = .empty
        var mediaState: MediaState = .idle
        var zoomFactor: Double = 1.0
        var isClosed = false
        let standIn: EngineStandInView

        init(session: EngineSession, standIn: EngineStandInView) {
            self.session = session
            self.standIn = standIn
        }

        func load(_ url: URL) { navigationState.url = url }
        func loadHTML(_ html: String, baseURL: URL?) {}
        func reload(ignoringCache: Bool) {}
        func stopLoading() {}
        func goBack() {}
        func goForward() {}
        func go(offset: Int) {}
        func sessionHistory() -> [SessionHistoryEntry] { [] }
        func currentCertificate() -> SiteCertificate? { nil }
        @discardableResult
        func evaluateJavaScript(_ script: String) async throws -> Any? { nil }
        func injectUserScript(_ script: UserScript) {}
        func find(_ text: String, options: FindOptions) {}
        func stopFinding(clearSelection: Bool) {}
        func cut() {}
        func copy() {}
        func paste() {}
        func selectAll() {}
        func setZoomFactor(_ factor: Double) { zoomFactor = factor }
        func setPreferredColorScheme(_ scheme: ContentColorScheme?) {}
        func setMuted(_ muted: Bool) { mediaState.isMuted = muted }
        func togglePictureInPicture() {}
        func capturePreview(rect: CGRect?, size: CGSize) async -> NSImage? { nil }
        func print() {}
        func savePage() {}
        func cancelDownload(id: UUID) {}
        func downloadResource(_ url: URL) {}
        func loadResourceData(_ url: URL) async -> Data? { nil }
        func showDeveloperTools(inspectAt point: CGPoint?) {}
        func closeDeveloperTools() {}
        func focus() {}
        func close() { isClosed = true }
        lazy var view: NSView = standIn
    }

    private func hostLikeProduction<V: View>(_ content: V, size: CGSize) -> NSWindow {
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: content)
        host.safeAreaRegions = []
        host.sizingOptions = []
        let container = OrbitWindowContentView(frame: NSRect(origin: .zero, size: size))
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        host.displayIfNeeded()
        return window
    }

    // Forces layout + an explicit CATransaction commit every slice, not just a RunLoop spin.
    @discardableResult
    private func settleUntil(_ window: NSWindow, timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        func settle() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
        settle()
        if condition() { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            settle()
            if condition() { return true }
        }
        return condition()
    }

    private static let size = CGSize(width: 1000, height: 700)

    private struct Composition: View {
        @Environment(AppEnvironment.self) private var env
        var body: some View {
            ZStack(alignment: .leading) {
                ContentCardView()
                HoverRevealedFloatingPanel(isRevealed: true, availableWidth: HoverPanelClickThroughTests.size.width)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_noPointOfTheRevealedPanelReachesThePageBehindIt
    func test_noPointOfTheRevealedPanelReachesThePageBehindIt() throws {
        let engine = EngineStandInView()
        let env = AppEnvironment.demo
        let tabID = try XCTUnwrap(env.activeTabID)
        env._test_attachWebContents(StandInWebContents(session: MockEngineSession(), standIn: engine), for: tabID)

        let window = hostLikeProduction(Composition().environment(env), size: Self.size)
        defer { window.orderOut(nil); env._test_detachWebContents(for: tabID) }
        _ = settleUntil(window, timeout: 6) { engine.window != nil && engine.convert(engine.bounds, to: nil).width > 0 }
        for _ in 0..<30 { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02)); window.displayIfNeeded() }

        let inset = OrbitHoverPanelMetrics.edgeInset
        let width = OrbitHoverPanelMetrics.overlayWidth(forSidebarWidth: env.effectiveSidebarWidth, availableWidth: Self.size.width)
        guard let themeFrame = window.contentView?.superview else { return XCTFail("no theme frame") }

        var leaks: [String] = []
        var probed = 0
        var y = inset + 6
        while y < Self.size.height - inset - 6 {
            var x = inset + 6
            while x < inset + width - 6 {
                probed += 1
                let hit = themeFrame.hitTest(NSPoint(x: x, y: y))
                if hit === engine || (hit.map { $0.isDescendant(of: engine) } ?? false) {
                    leaks.append("(\(Int(x)), \(Int(y)))")
                }
                x += 24
            }
            y += 24
        }
        print("[HOVER-PANEL-HIT] panel inset=\(inset) width=\(width) probed=\(probed) leaks=\(leaks.count) first=\(leaks.prefix(8))")
        XCTAssertGreaterThan(probed, 100)
        XCTAssertTrue(leaks.isEmpty, "\(leaks.count) of \(probed) points inside the revealed panel resolved to the page behind it, e.g. \(leaks.prefix(8))")
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_aTabRowScrolledOutOfViewNeverAnswersForAClickOnTheBottomBar
    func test_aTabRowScrolledOutOfViewNeverAnswersForAClickOnTheBottomBar() throws {
        let engine = EngineStandInView()
        let env = AppEnvironment.demo
        let profileID = env.createDefaultProfileIfNeeded()
        let tabID = try XCTUnwrap(env.activeTabID)
        let homeID = try XCTUnwrap(env.activeSpace?.id)
        env._test_attachWebContents(StandInWebContents(session: MockEngineSession(), standIn: engine), for: tabID)
        for index in 0..<3 {
            _ = env.createSpace(name: "Extra \(index)", icon: "circle", iconIsEmoji: false, theme: SpaceTheme(), profileID: profileID)
        }
        env.selectSpace(homeID, animated: false)

        let window = hostLikeProduction(Composition().environment(env), size: Self.size)
        defer { window.orderOut(nil); env._test_detachWebContents(for: tabID) }
        _ = settleUntil(window, timeout: 6) { engine.window != nil && engine.convert(engine.bounds, to: nil).width > 0 }
        for _ in 0..<30 { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02)); window.displayIfNeeded() }
        guard let themeFrame = window.contentView?.superview else { return XCTFail("no theme frame") }

        let inset = OrbitHoverPanelMetrics.edgeInset
        let width = OrbitHoverPanelMetrics.overlayWidth(forSidebarWidth: env.effectiveSidebarWidth, availableWidth: Self.size.width)
        let barY = inset + OrbitMetrics.sidebarInterSectionGap + OrbitMetrics.sidebarBottomBarHeight / 2
        var switched = 0
        var pageClicks = 0
        var answeredByARow: [String] = []
        // the first clicks switch to a Space with a long tab list, whose rows run on below the visible list and under the bar
        var x = inset + 40
        while x < inset + width - 40 {
            let startSpace = env.activeSpace?.id
            let startDowns = engine.mouseDowns
            if let hit = themeFrame.hitTest(NSPoint(x: x, y: barY)), hit is OrbitClickCatching, hit.bounds.width > 200 {
                answeredByARow.append("x=\(Int(x)) \(type(of: hit)) \(hit.convert(hit.bounds, to: nil).integral)")
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: barY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ) { window.sendEvent(event) }
            }
            for _ in 0..<10 { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
            if env.activeSpace?.id != startSpace { switched += 1 }
            pageClicks += engine.mouseDowns - startDowns
            x += 18
        }
        XCTAssertTrue(answeredByARow.isEmpty, "a tab row hidden behind the bottom bar took clicks meant for its icons: \(answeredByARow)")
        XCTAssertEqual(pageClicks, 0, "\(pageClicks) clicks on the bottom bar reached the page behind the panel")
        XCTAssertGreaterThanOrEqual(switched, 5, "only \(switched) of the clicks along the bar's icons switched Space")
    }
}
