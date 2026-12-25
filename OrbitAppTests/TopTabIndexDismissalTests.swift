import AppKit
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class TopTabIndexDismissalTests: XCTestCase {

    /// Stands in for the clock: a wait ends only when the test says that much time has passed.
    @MainActor
    private final class Waits {
        private var pending: [(duration: Duration, resume: CheckedContinuation<Void, Never>)] = []

        func sleep(_ duration: Duration) async {
            await withCheckedContinuation { pending.append((duration, $0)) }
        }

        var isEmpty: Bool { pending.isEmpty }
        func contains(_ duration: Duration) -> Bool { pending.contains { $0.duration == duration } }

        func finishAll() {
            let due = pending
            pending = []
            due.forEach { $0.resume.resume() }
        }
    }

    private static let index = CGRect(x: 72, y: 46, width: 702, height: 420)
    private static let count = CGRect(x: 115, y: 12.5, width: 62, height: 23)

    private var env: AppEnvironment!
    private var waits: Waits!
    private var dismissal: TopTabIndexDismissal!
    private var originalSettings: CollapsedSidebarSettings!
    private var suiteName = ""

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "OrbitTests-TopTabIndex-\(UUID().uuidString)"
        originalSettings = CollapsedSidebarSettings.shared
        CollapsedSidebarSettings.shared = CollapsedSidebarSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        CollapsedSidebarSettings.shared.style = .tabIndex
        env = AppEnvironment.demo
        env.isSidebarVisible = false
        env.topTabs.countFrame = Self.count
        let waits = Waits()
        self.waits = waits
        dismissal = TopTabIndexDismissal(env: env, sleep: { await waits.sleep($0) })
    }

    override func tearDown() async throws {
        dismissal.tearDown()
        waits.finishAll()
        env.isSidebarVisible = true
        CollapsedSidebarSettings.shared = originalSettings
        UserDefaults().removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    private var isOpen: Bool { env.topTabs.phase == .expanded }

    private func turns(until condition: () -> Bool = { false }) async {
        for _ in 0..<200 where !condition() { await Task.yield() }
    }

    /// What the layer does when the phase changes.
    private func present() {
        dismissal.presentationChanged(isOpen)
        if isOpen { dismissal.frameChanged(Self.index) }
    }

    private func openIndex() {
        env.openTopTabs(focusingKeyboard: false)
        present()
    }

    // MARK: - Closing

    func test_aPressOnThePageClosesAndOneOnTheIndexOrTheCountDoesNot() {
        openIndex()
        dismissal.pressed(at: CGPoint(x: 400, y: 200))
        XCTAssertTrue(isOpen)
        dismissal.pressed(at: CGPoint(x: Self.count.midX, y: Self.count.midY))
        XCTAssertTrue(isOpen, "the count button closes it itself, and would open it again")
        for point in [CGPoint(x: 400, y: Self.index.maxY + 1), CGPoint(x: 20, y: 200), CGPoint(x: 900, y: 200), CGPoint(x: 600, y: 24)] {
            openIndex()
            dismissal.pressed(at: point)
            XCTAssertFalse(isOpen, "a press at \(point) is the page's or its toolbar's")
        }
    }

    func test_nothingWaitsToCloseItWhileItIsOpen() async {
        openIndex()
        await turns()
        XCTAssertTrue(waits.isEmpty, "it was opened by a click, so the pointer has no say")
        XCTAssertTrue(isOpen)
    }

    func test_losingTheWindowClosesUnlessTheSwitchersOwnMenuHasIt() {
        openIndex()
        env.topTabs.holds = [.menu]
        dismissal.windowActivityChanged()
        XCTAssertTrue(isOpen, "a menu of its own leaves the window active")
        dismissal.isWindowActive = { false }
        dismissal.windowActivityChanged()
        XCTAssertFalse(isOpen)
    }

    func test_theEndOfAHoldClosesItOnlyIfTheWindowWasLostMeanwhile() {
        openIndex()
        env.topTabs.holds = [.popover]
        dismissal.holdsChanged()
        env.topTabs.holds = []
        dismissal.holdsChanged()
        XCTAssertTrue(isOpen)
        env.topTabs.holds = [.popover]
        dismissal.isWindowActive = { false }
        dismissal.holdsChanged()
        XCTAssertTrue(isOpen, "held")
        env.topTabs.holds = []
        dismissal.holdsChanged()
        XCTAssertFalse(isOpen)
    }

    func test_theFirstEscapeBelongsToAnOpenMenuOrNameField() {
        openIndex()
        for hold in [TopTabHold.menu, .popover, .rename] {
            env.topTabs.holds = [hold]
            XCTAssertFalse(env.handleTopTabEscape())
            XCTAssertTrue(isOpen)
        }
        env.topTabs.holds = [.keyboard]
        XCTAssertTrue(env.handleTopTabEscape())
        XCTAssertFalse(isOpen)
        XCTAssertFalse(env.handleTopTabEscape(), "with nothing open Escape is the page's")
    }

    // MARK: - Drags

    func test_aTabDraggedOffTheIndexUncoversThePageAtOnce() {
        for outside in [CGPoint(x: 400, y: Self.index.maxY + 1), CGPoint(x: Self.index.maxX + 1, y: 200)] {
            openIndex()
            dismissal.dragMoved(to: CGPoint(x: 400, y: 200))
            XCTAssertTrue(isOpen)
            dismissal.dragMoved(to: CGPoint(x: 400, y: 30))
            XCTAssertTrue(isOpen, "above it is the toolbar, where no page can take the tab")
            dismissal.dragMoved(to: outside)
            XCTAssertFalse(isOpen)
            present()
            XCTAssertFalse(dismissal.swallows(CGPoint(x: 400, y: 200)), "a drop area must not be covered while the index goes away")
            XCTAssertTrue(env.topTabs.coveredFrame.isNull)
        }
    }

    // MARK: - Clicks while closing

    func test_clicksAreSwallowedUntilTheIndexIsGoneAndADoubleClickIsOver() async {
        let point = CGPoint(x: 400, y: 200)
        openIndex()
        XCTAssertEqual(env.topTabs.indexBottom, Self.index.maxY)
        XCTAssertFalse(dismissal.swallows(point))
        env.closeTopTabs()
        present()
        XCTAssertTrue(dismissal.swallows(point))
        XCTAssertFalse(dismissal.swallows(CGPoint(x: 900, y: 200)), "the page beside the index is never blocked")
        XCTAssertEqual(env.topTabs.indexBottom, 0, "the notices move back up as it goes")

        dismissal.animationFinished(presented: false)
        XCTAssertTrue(dismissal.swallows(point), "the second half of a double-click can still arrive")
        await turns { waits.contains(.seconds(NSEvent.doubleClickInterval)) }
        waits.finishAll()
        await turns { !dismissal.swallows(point) }
        XCTAssertFalse(dismissal.swallows(point))
        XCTAssertTrue(env.topTabs.coveredFrame.isNull)
    }

    func test_openingAgainWhileClosingTakesClicksAtOnce() {
        openIndex()
        env.closeTopTabs()
        present()
        openIndex()
        XCTAssertFalse(dismissal.swallows(CGPoint(x: 400, y: 200)))
        dismissal.animationFinished(presented: false)
        XCTAssertEqual(env.topTabs.coveredFrame, Self.index, "the end of the earlier animation must not uncover the page")
    }

    func test_thePointerSurfaceTakesClicksOnlyWhileClosing() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let surface = TopTabPointerView(env: env, dismissal: dismissal)
        surface.frame = host.bounds
        host.addSubview(surface)
        let overIndex = NSPoint(x: 400, y: 500)

        openIndex()
        XCTAssertNil(surface.hitTest(overIndex), "an open index takes its own clicks")
        env.closeTopTabs()
        present()
        XCTAssertTrue(surface.hitTest(overIndex) === surface)
        XCTAssertNil(surface.hitTest(NSPoint(x: 400, y: 100)))
        XCTAssertFalse(TopTabPointerView.isPress(.scrollWheel), "scrolling the page is not a click")
    }
}

@MainActor
final class TopTabIndexPlacementTests: XCTestCase {
    private let count = CGRect(x: 115, y: 12.5, width: 62, height: 23)

    func test_theBeakPointsAtTheCountAndTheIndexStaysInsideTheWindow() {
        let wide = CGSize(width: 1440, height: 900)
        let crowded = CGSize(width: 1000, height: 509)
        let drawn = TopTabIndexPlacement.origin(for: CGSize(width: 702, height: 473), below: count, in: wide)
        XCTAssertEqual(drawn.x, 74.5)
        XCTAssertEqual(drawn.y, 46)
        XCTAssertEqual(TopTabIndexPlacement.beakX(of: count, in: CGRect(origin: drawn, size: CGSize(width: 702, height: 473))), TopTabIndexPlacement.beakInset)

        for (window, index) in [(wide, crowded), (CGSize(width: 1020, height: 700), crowded), (CGSize(width: 760, height: 480), CGSize(width: 702, height: 424))] {
            let room = TopTabIndexPlacement.room(below: count, in: window)
            let size = CGSize(width: min(index.width, room.width), height: min(index.height, room.height))
            let frame = CGRect(origin: TopTabIndexPlacement.origin(for: size, below: count, in: window), size: size)
            XCTAssertGreaterThanOrEqual(frame.minX, TopTabIndexPlacement.windowMargin)
            XCTAssertLessThanOrEqual(frame.maxX, window.width - TopTabIndexPlacement.windowMargin)
            XCTAssertLessThanOrEqual(frame.maxY, window.height - TopTabIndexPlacement.windowMargin)
            XCTAssertEqual(frame.minX + TopTabIndexPlacement.beakX(of: count, in: frame), count.midX, accuracy: 0.01, "at \(window)")
        }
    }

    func test_growingNeverPassesFullSizeAndStartsAtTheBeak() {
        let tip = CGPoint(x: 146, y: 38)
        func moved(_ point: CGPoint, _ progress: CGFloat) -> CGPoint {
            let transform = TopTabIndexGrowth(progress: progress, tip: tip).effectValue(size: CGSize(width: 1000, height: 700))
            return CGPoint(x: transform.m11 * point.x + transform.m31, y: transform.m22 * point.y + transform.m32)
        }
        let corner = CGPoint(x: 776, y: 519)
        XCTAssertEqual(moved(corner, 1.08), corner, "the spring's overshoot")
        XCTAssertEqual(moved(corner, 1), corner)
        XCTAssertLessThan(moved(corner, 0).x, corner.x)
        XCTAssertEqual(moved(tip, 0).x, tip.x, accuracy: 0.01)
        XCTAssertEqual(moved(tip, 0).y, tip.y, accuracy: 0.01)
    }

    func test_noticesStandBelowTheIndexButNeverBelowTheWindow() {
        XCTAssertEqual(TopTabNoticePlacement.y(top: 519, height: 90, windowHeight: 900), 519)
        XCTAssertEqual(TopTabNoticePlacement.y(top: 470, height: 90, windowHeight: 480), 390)
        XCTAssertEqual(TopTabNoticePlacement.y(top: 0, height: 90, windowHeight: 900), 0)
    }
}

@MainActor
final class ToolbarTabIndexFitTests: XCTestCase {
    /// The toolbar's own width in a window, less what it keeps free at both ends.
    private func room(window: CGFloat, borderless: Bool = false) -> CGFloat {
        let edges = borderless ? 0 : 2 * OrbitMetrics.cardInset
        let leading = borderless ? OrbitWindowControlMetrics.leadingInset : OrbitToolbarMetrics.leadingPadding
        return window - edges - leading - OrbitToolbarMetrics.trailingPadding
    }

    private func content(_ count: Int = 12, temporary: Bool = false, incognito: Bool = false, split: Bool = false, controls: Bool = true) -> ToolbarTabIndexFit.Content {
        .init(countWidth: ToolbarTabCount.width(count), showsWindowControls: controls, showsSplitClose: split, isIncognito: incognito, isTemporary: temporary)
    }

    func test_anOrdinaryToolbarKeepsEverythingAtTheSmallestWindow() {
        for borderless in [false, true] {
            let fit = ToolbarTabIndexFit(width: room(window: 760, borderless: borderless), content: content(43))
            XCTAssertTrue(fit.showsNavigation && fit.showsAllTrailing)
            XCTAssertGreaterThanOrEqual(fit.addressWidth, ToolbarTabIndexFit.comfortableAddressWidth)
        }
    }

    func test_theTornOffWarningShortensBeforeItReachesTheAddress() throws {
        let wide = ToolbarTabIndexFit(width: room(window: 1440), content: content(3, temporary: true))
        let narrow = ToolbarTabIndexFit(width: room(window: 760), content: content(3, temporary: true))
        let full = try XCTUnwrap(wide.warningWidth), short = try XCTUnwrap(narrow.warningWidth)
        XCTAssertGreaterThan(full, short)
        XCTAssertGreaterThanOrEqual(wide.addressWidth, ToolbarTabIndexFit.comfortableAddressWidth)
        XCTAssertGreaterThanOrEqual(narrow.addressWidth, ToolbarTabIndexFit.readableAddressWidth)
        XCTAssertTrue(narrow.showsNavigation)
        let word = ToolbarTabCount.width(of: "Temporary", in: .systemFont(ofSize: 11, weight: .semibold))
        XCTAssertGreaterThan(short, word + 24, "never less than its symbol and the word")
        XCTAssertTrue(wide.namesMove && !narrow.namesMove, "the button is named only where the address keeps its room")
        let middle = ToolbarTabIndexFit(width: room(window: 960), content: content(3, temporary: true))
        XCTAssertFalse(middle.namesMove)
        XCTAssertLessThan(try XCTUnwrap(middle.warningWidth), full)
    }

    func test_aNarrowPaneGivesUpButtonsBeforeTheCountOrTheWarning() throws {
        let pane = ToolbarTabIndexFit(width: 380, content: content(split: true))
        XCTAssertTrue(pane.showsNavigation)
        XCTAssertFalse(pane.showsAllTrailing)
        let narrower = ToolbarTabIndexFit(width: 338, content: content(split: true))
        XCTAssertFalse(narrower.showsNavigation, "Back, Forward and Reload are in the menu then")
        XCTAssertTrue(narrower.showsAddress)
        let torn = ToolbarTabIndexFit(width: 338, content: content(temporary: true, split: true))
        XCTAssertFalse(torn.showsNavigation)
        XCTAssertNotNil(torn.warningWidth)
        let incognito = ToolbarTabIndexFit(width: 338, content: content(incognito: true))
        XCTAssertFalse(incognito.spellsIncognito)
    }

    func test_withoutTheWindowControlsTheirRoomGoesToTheAddress() {
        let with = ToolbarTabIndexFit(width: 700, content: content())
        let without = ToolbarTabIndexFit(width: 700, content: content(controls: false))
        XCTAssertEqual(without.addressWidth - with.addressWidth, OrbitWindowControlMetrics.clusterWidth + ToolbarTabIndexFit.controlsGap)
    }

    func test_theAddressIsCentredUntilTheButtonsPushIt() {
        XCTAssertEqual(ToolbarTabIndexFit.addressX(width: 1390, leading: 240, trailing: 54, address: 160), 615)
        for (width, leading, address) in [(CGFloat(710), CGFloat(364), CGFloat(200)), (710, 240, 400), (338, 240, 28)] {
            let x = ToolbarTabIndexFit.addressX(width: width, leading: leading, trailing: 54, address: address)
            XCTAssertGreaterThanOrEqual(x, leading + ToolbarTabIndexFit.addressGap)
            XCTAssertLessThanOrEqual(x + address, width - 54 - ToolbarTabIndexFit.addressGap)
        }
    }
}
