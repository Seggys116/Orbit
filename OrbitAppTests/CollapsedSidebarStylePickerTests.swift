import AppKit
import SwiftUI
import XCTest
@testable import Orbit

// MARK: - Shared helpers

@MainActor
private func makeEnvironment() -> AppEnvironment { AppEnvironment.demo }

@MainActor
private func keyDown(_ functionKey: Int, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    let characters = String(try XCTUnwrap(UnicodeScalar(UInt32(functionKey))))
    return try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers.union([.numericPad, .function]),
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
    ))
}

@MainActor private func leftArrow() throws -> NSEvent { try keyDown(NSLeftArrowFunctionKey, keyCode: 123) }
@MainActor private func rightArrow() throws -> NSEvent { try keyDown(NSRightArrowFunctionKey, keyCode: 124) }
@MainActor private func downArrow() throws -> NSEvent { try keyDown(NSDownArrowFunctionKey, keyCode: 125) }
@MainActor private func upArrow() throws -> NSEvent { try keyDown(NSUpArrowFunctionKey, keyCode: 126) }

private func differingFraction(_ a: RenderedImage, _ b: RenderedImage, in rect: CGRect, tolerance: Double = 0.06) -> Double {
    var differing = 0
    var total = 0
    for y in Int(rect.minY)..<Int(rect.maxY) {
        for x in Int(rect.minX)..<Int(rect.maxX) {
            total += 1
            if !a.color(atX: x, y: y).isApproximately(b.color(atX: x, y: y), tolerance: tolerance) { differing += 1 }
        }
    }
    return total == 0 ? 0 : Double(differing) / Double(total)
}

// MARK: - The stored choice

@MainActor
final class CollapsedSidebarSettingsTests: XCTestCase {

    private var suiteName: String!
    private var store: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "OrbitAppTests-CollapsedSidebar-\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        store?.removePersistentDomain(forName: suiteName)
        store = nil
        super.tearDown()
    }

    func test_theSidebarOverlayIsTheDefault() {
        XCTAssertEqual(CollapsedSidebarSettings(defaults: store).style, .sidebarOverlay)
        XCTAssertNil(store.string(forKey: CollapsedSidebarSettings.defaultsKey), "Reading the default must not store it.")
    }

    func test_everyChoiceSurvivesARelaunch() throws {
        for style in [CollapsedSidebarStyle.oneRow, .tabIndex, .sidebarOverlay] {
            CollapsedSidebarSettings(defaults: store).style = style
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            XCTAssertEqual(CollapsedSidebarSettings(defaults: reopened).style, style)
        }
    }

    func test_anUnknownStoredValueFallsBackToTheOverlay() {
        store.set("carousel", forKey: CollapsedSidebarSettings.defaultsKey)
        XCTAssertEqual(CollapsedSidebarSettings(defaults: store).style, .sidebarOverlay)
    }
}

// MARK: - Clicks and arrow keys, through the picker the General pane shows

@MainActor
final class CollapsedSidebarStylePickerInputTests: XCTestCase {

    private static let size = CGSize(width: 484, height: 220)

    private var suiteName: String!
    private var store: UserDefaults!
    private var settings: CollapsedSidebarSettings!
    private var originalShared: CollapsedSidebarSettings!
    private var window: NSWindow?
    private lazy var env: AppEnvironment = makeEnvironment()

    override func setUp() {
        super.setUp()
        suiteName = "OrbitAppTests-CollapsedSidebarPicker-\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
        settings = CollapsedSidebarSettings(defaults: store)
        originalShared = CollapsedSidebarSettings.shared
        CollapsedSidebarSettings.shared = settings
    }

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        CollapsedSidebarSettings.shared = originalShared
        store?.removePersistentDomain(forName: suiteName)
        settings = nil
        store = nil
        super.tearDown()
    }

    private func firstControl(in view: NSView) -> CollapsedSidebarPickerControl? {
        if let control = view as? CollapsedSidebarPickerControl { return control }
        return view.subviews.lazy.compactMap { self.firstControl(in: $0) }.first
    }

    private func mount() throws -> (window: NSWindow, control: CollapsedSidebarPickerControl) {
        let host = NSHostingView(rootView: CollapsedSidebarStylePicker()
            .environment(env)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading))
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: Self.size)
        let window = UnconstrainedTestWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        self.window = window
        let control = try XCTUnwrap(firstControl(in: host), "The picker mounted no control, so nothing would answer a click.")
        XCTAssertGreaterThan(control.bounds.width, 0, "The control must cover the cards.")
        return (window, control)
    }

    private func click(_ card: CollapsedSidebarCardControl, at unit: CGPoint, in window: NSWindow) throws {
        let point = card.convert(NSPoint(x: card.bounds.width * unit.x, y: card.bounds.height * unit.y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
    }

    private func card(_ style: CollapsedSidebarStyle, of control: CollapsedSidebarPickerControl) throws -> CollapsedSidebarCardControl {
        try XCTUnwrap(control.cards.first { $0.style == style })
    }

    func test_aClickAnywhereOnACardChoosesIt() throws {
        let (window, control) = try mount()
        let corners = [CGPoint(x: 0.03, y: 0.04), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.97, y: 0.96)]
        for corner in corners {
            for style in [CollapsedSidebarStyle.tabIndex, .oneRow, .sidebarOverlay] {
                try click(card(style, of: control), at: corner, in: window)
                XCTAssertEqual(settings.style, style, "A click at \(corner) of \(style.title) did not choose it.")
                XCTAssertEqual(CollapsedSidebarSettings(defaults: store).style, style, "The choice must be stored at once.")
            }
        }
    }

    func test_theGapBetweenCardsChoosesNothing() throws {
        let (_, control) = try mount()
        let first = try card(.sidebarOverlay, of: control)
        let container = try XCTUnwrap(control.superview)
        let gap = control.convert(NSPoint(x: first.frame.maxX + CollapsedSidebarPickerMetrics.cardSpacing / 2, y: control.bounds.midY), to: container)
        XCTAssertNil(control.hitTest(gap))
    }

    func test_arrowKeysMoveTheChoiceAndTheFocusAndWrapAtTheEnds() throws {
        let (window, control) = try mount()
        XCTAssertTrue(window.makeFirstResponder(try card(.sidebarOverlay, of: control)))

        let steps: [(NSEvent, CollapsedSidebarStyle)] = [
            (try rightArrow(), .oneRow), (try downArrow(), .tabIndex), (try rightArrow(), .sidebarOverlay),
            (try leftArrow(), .tabIndex), (try upArrow(), .oneRow),
        ]
        for (event, expected) in steps {
            try XCTUnwrap(window.firstResponder).keyDown(with: event)
            XCTAssertEqual(settings.style, expected)
            XCTAssertEqual((window.firstResponder as? CollapsedSidebarCardControl)?.style, expected, "The keyboard focus must follow the choice.")
        }
    }

    func test_aClickGivesTheArrowKeysToTheCards() throws {
        let (window, control) = try mount()
        try click(card(.oneRow, of: control), at: CGPoint(x: 0.5, y: 0.5), in: window)
        try XCTUnwrap(window.firstResponder).keyDown(with: rightArrow())
        XCTAssertEqual(settings.style, .tabIndex)
    }

    func test_aVoiceOverPressChangesTheSharedSetting() throws {
        let (_, control) = try mount()
        XCTAssertTrue(try card(.tabIndex, of: control).accessibilityPerformPress())
        XCTAssertEqual(settings.style, .tabIndex)
    }
}

// MARK: - The control on its own

@MainActor
final class CollapsedSidebarPickerControlTests: XCTestCase {

    private func selectedValues(_ control: CollapsedSidebarPickerControl) -> [Int?] {
        control.cards.map { $0.accessibilityValue() as? Int }
    }

    func test_itReadsAsARadioGroupWithNameDescriptionAndSelectedState() {
        let control = CollapsedSidebarPickerControl(selection: .sidebarOverlay)

        XCTAssertTrue(control.isAccessibilityElement())
        XCTAssertEqual(control.accessibilityRole(), .radioGroup)
        XCTAssertEqual(control.accessibilityLabel(), "When the sidebar is hidden")

        let buttons = control.accessibilityChildren() as? [CollapsedSidebarCardControl]
        XCTAssertEqual(buttons?.map(\.style), [.sidebarOverlay, .oneRow, .tabIndex])
        for button in control.cards {
            XCTAssertTrue(button.isAccessibilityElement())
            XCTAssertEqual(button.accessibilityRole(), .radioButton)
        }
        XCTAssertEqual(control.cards.map { $0.accessibilityLabel() }, [
            "Sidebar overlay. Slides in from the left edge.",
            "One row. Tabs share the address row.",
            "Tab index. The tab count opens a list.",
        ])
        XCTAssertEqual(selectedValues(control), [1, 0, 0])

        control.choose(.tabIndex)
        XCTAssertEqual(selectedValues(control), [0, 0, 1])

        control.selection = .oneRow
        XCTAssertEqual(selectedValues(control), [0, 1, 0], "A choice made elsewhere must be read out correctly too.")
    }

    func test_choosingTheCurrentCardReportsNothing() {
        let control = CollapsedSidebarPickerControl(selection: .oneRow)
        var chosen: [CollapsedSidebarStyle] = []
        control.onChoose = { chosen.append($0) }
        control.choose(.oneRow)
        XCTAssertEqual(chosen, [])
        control.choose(.tabIndex)
        XCTAssertEqual(chosen, [.tabIndex])
    }

    func test_arrowsWithACommandKeyAreLeftForTheirShortcuts() throws {
        let control = CollapsedSidebarPickerControl(selection: .sidebarOverlay)
        control.cards[0].keyDown(with: try keyDown(NSRightArrowFunctionKey, keyCode: 124, modifiers: .command))
        XCTAssertEqual(control.selection, .sidebarOverlay)
    }

    func test_movingStraightToTheNextCardKeepsThatCardHovered() {
        let control = CollapsedSidebarPickerControl(selection: .sidebarOverlay)
        var reported: [CollapsedSidebarStyle?] = []
        control.onHover = { reported.append($0) }

        control.pointerEntered(.sidebarOverlay)
        control.pointerEntered(.oneRow)
        control.pointerLeft(.sidebarOverlay)
        XCTAssertEqual(reported, [.sidebarOverlay, .oneRow], "The late exit of the first card must not clear the second.")

        control.pointerLeft(.oneRow)
        XCTAssertEqual(reported, [.sidebarOverlay, .oneRow, nil])
    }

    func test_cardsShareTheWidthEquallyAndStayInsideItWhenNarrow() {
        for width in [CGFloat(484), 300, 120, 10, 0] {
            let frames = CollapsedSidebarPickerMetrics.cardFrames(in: CGRect(x: 0, y: 0, width: width, height: 150))
            XCTAssertEqual(frames.count, 3)
            XCTAssertTrue(frames.allSatisfy { $0.width == frames[0].width && $0.width >= 0 })
            if width > CollapsedSidebarPickerMetrics.cardSpacing * 2 {
                XCTAssertEqual(frames[2].maxX, width, accuracy: 0.01)
            }
        }
    }
}

// MARK: - The story

@MainActor
final class CollapsedSidebarStoryTests: XCTestCase {

    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    func test_aCardThatIsAlreadyPlayingIsNotRestarted() {
        var story = CollapsedSidebarStory()
        XCTAssertEqual(story.run, 0, "Nothing plays until the pointer arrives or the card is chosen.")
        story.play(at: start)
        story.play(at: start.addingTimeInterval(0.5))
        XCTAssertEqual(story.run, 1, "Clicking a card the pointer has just reached must not jump its story back.")
        story.play(at: start.addingTimeInterval(CollapsedSidebarStory.duration + 0.1))
        XCTAssertEqual(story.run, 2)
    }

    func test_leavingMidwaySettlesAndLeavingAfterwardsDoesNothing() {
        var story = CollapsedSidebarStory()
        story.settle(at: start)
        XCTAssertEqual(story.run, 0)

        story.play(at: start)
        story.settle(at: start.addingTimeInterval(0.4))
        XCTAssertTrue(story.isSettling)
        XCTAssertEqual(story.run, 2)

        story.play(at: start.addingTimeInterval(0.5))
        XCTAssertFalse(story.isSettling, "Coming back plays the story again.")
        XCTAssertEqual(story.run, 3)

        story.settle(at: start.addingTimeInterval(10))
        XCTAssertEqual(story.run, 3, "A finished story is already at rest.")
    }

    func test_everyStoryStartsAndEndsOnTheStill() {
        for style in CollapsedSidebarStyle.allCases {
            let still = CollapsedSidebarStoryFrame(style: style, progress: 1)
            XCTAssertEqual(CollapsedSidebarStoryFrame(style: style, progress: 0), still)
            XCTAssertEqual(still.change, 1)
            XCTAssertEqual(CollapsedSidebarStoryFrame(style: style, progress: 0.19).change, 0, accuracy: 0.001, "The story has to begin from the closed state.")
        }
    }

    func test_nothingOpensBeforeThePointerArrives() {
        for (style, progress) in [(CollapsedSidebarStyle.sidebarOverlay, 0.49), (.oneRow, 0.49), (.tabIndex, 0.3)] {
            let arrived = CollapsedSidebarStoryFrame(style: style, progress: progress)
            XCTAssertEqual(arrived.pointer, CollapsedSidebarStoryFrame(style: style, progress: 1).pointer)
            XCTAssertEqual(arrived.change, 0)
        }
        XCTAssertLessThan(CollapsedSidebarStoryFrame(style: .sidebarOverlay, progress: 0.49).pointer.x, 5, "The pointer touches the left edge.")
        let click = CollapsedSidebarStoryFrame(style: .tabIndex, progress: 0.3).pointer
        XCTAssertTrue(CGRect(x: 31, y: 3.2, width: 21, height: 6.6).contains(click), "The pointer clicks the tab count.")
    }

    func test_theIndexOpensThenARowIsPickedThenItClosesAndEndsOpen() {
        func frame(_ progress: Double) -> CollapsedSidebarStoryFrame { CollapsedSidebarStoryFrame(style: .tabIndex, progress: progress) }

        XCTAssertEqual(frame(0.42).change, 1, accuracy: 0.001, "The click on the count opens the index.")
        XCTAssertEqual(frame(0.42).page, 0, "Opening the index leaves the page alone.")

        let picking = frame(0.6)
        XCTAssertTrue(CGRect(x: 49.5, y: 50.8, width: 64, height: 8).contains(picking.pointer), "The pointer goes to a row.")
        XCTAssertEqual(picking.change, 1, accuracy: 0.001)
        XCTAssertEqual(picking.page, 0)

        XCTAssertEqual(frame(0.72).page, 1, accuracy: 0.001, "Picking the row changes the page.")
        XCTAssertEqual(frame(0.72).change, 0, accuracy: 0.001, "Picking the row closes the index.")
        XCTAssertEqual(frame(1).change, 1, "The still shows the index open.")
    }

    func test_leavingMidwayGoesStraightToTheStillFromWhereverTheStoryWas() {
        for style in CollapsedSidebarStyle.allCases {
            let still = CollapsedSidebarStoryFrame(style: style, progress: 1)
            for progress in [0.05, 0.25, 0.45, 0.65, 0.8] {
                let left = CollapsedSidebarStoryFrame(style: style, progress: progress)
                XCTAssertEqual(CollapsedSidebarStoryFrame(style: style, playback: CollapsedSidebarPlayback(progress: progress, settled: 0)), left)
                XCTAssertEqual(CollapsedSidebarStoryFrame(style: style, playback: CollapsedSidebarPlayback(progress: progress, settled: 1)), still)

                let halfway = CollapsedSidebarStoryFrame(style: style, playback: CollapsedSidebarPlayback(progress: progress, settled: 0.5))
                XCTAssertEqual(halfway.change, (left.change + still.change) / 2, accuracy: 0.001, "\(style) must not replay the rest of its story on the way.")
            }
        }
    }
}

// MARK: - What is drawn

@MainActor
final class CollapsedSidebarStylePickerRenderTests: XCTestCase {

    private static let size = CGSize(width: 160, height: 100)
    private static let whole = CGRect(origin: .zero, size: size)
    private static let blue = SpaceTheme(style: .solid, colors: [ThemeColor(red: 0.17, green: 0.38, blue: 0.62)], grain: 0)
    private static let pale = SpaceTheme(style: .solid, colors: [ThemeColor(red: 0.86, green: 0.91, blue: 0.87)], grain: 0)

    private func miniature(
        _ style: CollapsedSidebarStyle,
        theme: SpaceTheme = CollapsedSidebarStylePickerRenderTests.blue,
        progress: Double = 1,
        appearance: NSAppearance.Name = .darkAqua
    ) -> RenderedImage {
        render(CollapsedSidebarMiniature(style: style, theme: theme, playback: CollapsedSidebarPlayback(progress: progress)), size: Self.size, appearance: appearance)
    }

    func test_theThreeCardsDifferAtRestInLightAndDark() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for theme in [Self.blue, Self.pale] {
                let images = CollapsedSidebarStyle.allCases.map { ($0, miniature($0, theme: theme, appearance: appearance)) }
                for (index, first) in images.enumerated() {
                    for second in images.dropFirst(index + 1) {
                        let fraction = differingFraction(first.1, second.1, in: Self.whole)
                        if fraction <= 0.15 {
                            first.1.writeDiagnosticPNG(named: "CollapsedSidebar_\(first.0)_\(appearance.rawValue)")
                            second.1.writeDiagnosticPNG(named: "CollapsedSidebar_\(second.0)_\(appearance.rawValue)")
                        }
                        XCTAssertGreaterThan(fraction, 0.15, "\(first.0) and \(second.0) look too alike in \(appearance.rawValue).")
                    }
                }
            }
        }
    }

    func test_theWindowTakesTheSpaceColourAndTheAppearance() {
        for style in CollapsedSidebarStyle.allCases {
            let dark = miniature(style).color(atX: 120, y: 99)
            let light = miniature(style, appearance: .aqua).color(atX: 120, y: 99)
            let pale = miniature(style, theme: Self.pale).color(atX: 120, y: 99)
            XCTAssertFalse(dark.isApproximately(light, tolerance: 0.015), "\(style) ignores light and dark: \(dark) and \(light).")
            XCTAssertFalse(dark.isApproximately(pale, tolerance: 0.2), "\(style) ignores the Space's colour.")
        }
    }

    func test_theSidebarAndTheIndexFloatOverAPageThatDoesNotMove() {
        let cases: [(style: CollapsedSidebarStyle, closed: Double, open: Double, covered: CGRect, uncovered: [CGRect])] = [
            (.sidebarOverlay, 0.49, 1, CGRect(x: 14, y: 12, width: 40, height: 80), [CGRect(x: 74, y: 12, width: 82, height: 84)]),
            (.tabIndex, 0.3, 0.42, CGRect(x: 12, y: 28, width: 100, height: 46), [
                CGRect(x: 126, y: 12, width: 30, height: 84), CGRect(x: 6, y: 87, width: 148, height: 9),
            ]),
        ]
        for example in cases {
            let before = miniature(example.style, progress: example.closed)
            let after = miniature(example.style, progress: example.open)
            XCTAssertGreaterThan(differingFraction(before, after, in: example.covered), 0.5, "\(example.style) must open over the page.")
            for area in example.uncovered {
                XCTAssertEqual(differingFraction(before, after, in: area), 0, "\(example.style) moved the page underneath.")
            }
        }
    }

    func test_pickingARowInTheIndexChangesThePage() {
        let before = miniature(.tabIndex, progress: 0.3)
        let after = miniature(.tabIndex, progress: 0.72)
        XCTAssertGreaterThan(differingFraction(before, after, in: CGRect(x: 12, y: 24, width: 136, height: 64)), 0.3)
    }

    func test_pickingAnotherTabInTheRowChangesThePageAndTheAddress() {
        let before = miniature(.oneRow, progress: 0.49)
        let after = miniature(.oneRow)
        XCTAssertGreaterThan(differingFraction(before, after, in: CGRect(x: 12, y: 24, width: 136, height: 64)), 0.3)
        XCTAssertGreaterThan(differingFraction(before, after, in: CGRect(x: 58, y: 3, width: 44, height: 8)), 0.3, "The address goes to the tab that was picked.")
    }

    func test_thePickerFitsTheSettingsColumnAndNarrowerOnes() {
        let env = makeEnvironment()
        let inset: CGFloat = OrbitControlMetrics.sectionPadding
        for width in [CGFloat(484), 300] {
            let canvas = CGSize(width: width + inset * 2 + 80, height: 320)
            let rendered = render(
                CollapsedSidebarStylePicker()
                    .environment(env)
                    .environment(\.orbitScreenshotModeDragDisabled, true)
                    .frame(width: width)
                    .padding(inset),
                size: canvas
            )
            guard let box = rendered.boundingBoxOfContent() else { return XCTFail("The picker drew nothing at \(width).") }
            XCTAssertLessThanOrEqual(box.maxX, width + inset * 2, "The cards run out of the section at \(width).")
            XCTAssertLessThan(box.maxY, canvas.height, "The cards are cut off at \(width).")

            for frame in CollapsedSidebarPickerMetrics.cardFrames(in: CGRect(x: inset, y: 0, width: width, height: canvas.height)) {
                XCTAssertTrue(rendered.containsNonBackgroundPixels(in: frame.insetBy(dx: 8, dy: 60), background: .clear), "A card is missing at \(width).")
            }
        }
    }

    func test_onlyTheChosenCardHasTheAccentRing() {
        let size = CGSize(width: 180, height: 170)
        let edge = CGRect(x: 14 - CollapsedSidebarPickerMetrics.selectionOutset, y: 40, width: 2, height: 30)
        func edgeColour(isSelected: Bool) -> RGBA {
            render(
                CollapsedSidebarStyleCard(style: .oneRow, theme: Self.blue, isSelected: isSelected).frame(width: 152).padding(14),
                size: size
            ).averageColor(in: edge)
        }
        XCTAssertGreaterThan(edgeColour(isSelected: true).a, 0.9)
        XCTAssertLessThan(edgeColour(isSelected: false).a, 0.05)
    }
}
