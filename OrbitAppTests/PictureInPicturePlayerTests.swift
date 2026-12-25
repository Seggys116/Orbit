import AppKit
import XCTest
@testable import Orbit

@MainActor
final class PictureInPicturePlayerTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1000)

    private func playback(_ changes: [String: Any] = [:]) throws -> PictureInPicturePlayback {
        let body: [String: Any] = [
            "time": 30, "duration": 120, "start": 0, "end": 120, "rate": 1, "paused": false, "ended": false, "muted": false, "waiting": false,
        ]
        return try XCTUnwrap(PictureInPicturePlayback(message: body.merging(changes) { $1 }, at: now))
    }

    private func panel(_ state: PictureInPicturePlayback) -> PictureInPicturePanel {
        let panel = PictureInPicturePanel(videoSize: NSSize(width: 1280, height: 720), stackIndex: 0)
        panel.setContentSize(NSSize(width: 480, height: 270))
        panel.controls.playback = state
        panel.controls.layoutSubtreeIfNeeded()
        return panel
    }

    private func event(_ type: NSEvent.EventType, _ view: NSView, x: CGFloat? = nil) throws -> NSEvent {
        let point = view.convert(NSPoint(x: x ?? view.bounds.midX, y: view.bounds.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    // MARK: Time

    func testTimeMovesWhilePlayingAndHoldsWhenPausedOrWaiting() throws {
        let later = now.addingTimeInterval(4)
        XCTAssertEqual(try playback().time(at: later), 34, accuracy: 0.001)
        XCTAssertEqual(try playback(["rate": 2]).time(at: later), 38, accuracy: 0.001)
        XCTAssertEqual(try playback(["paused": true]).time(at: later), 30)
        XCTAssertEqual(try playback(["waiting": true]).time(at: later), 30)
        XCTAssertEqual(try playback(["time": 119]).time(at: later), 120, "Time must not run past the end.")
    }

    func testALiveStreamScrubsOnlyWhatItLetsYouGoBackTo() throws {
        let live = try playback(["duration": NSNull(), "start": 100, "end": 1900])
        XCTAssertTrue(live.isLive)
        XCTAssertEqual(live.span, 100...1900)
        XCTAssertNil(try playback(["duration": NSNull(), "start": 100, "end": 110]).span, "Ten seconds of buffer is not worth a scrubber.")
    }

    func testAnUnreadableReportIsRefused() {
        XCTAssertNil(PictureInPicturePlayback(message: "nonsense", at: now))
    }

    func testClockText() {
        XCTAssertEqual(PictureInPicturePlayback.clock(65), "1:05")
        XCTAssertEqual(PictureInPicturePlayback.clock(3661), "1:01:01")
        XCTAssertEqual(PictureInPicturePlayback.clock(.infinity), "--:--")
    }

    // MARK: Hover and commands

    func testEveryControlLightsUpUnderThePointerAndRunsItsCommand() throws {
        let panel = panel(try playback())
        defer { panel.dismantle() }
        let controls = panel.controls
        controls.setTracks(previous: true, next: true)
        controls.layoutSubtreeIfNeeded()
        var sent: [PictureInPictureControls.Command] = []
        controls.onCommand = { sent.append($0) }

        let expected: [(PictureInPictureButton, PictureInPictureControls.Command)] = [
            (controls.backButton, .skip(-10)), (controls.forwardButton, .skip(10)), (controls.playButton, .pause),
            (controls.closeButton, .close), (controls.returnButton, .returnToTab),
            (controls.previousButton, .previousTrack), (controls.nextButton, .nextTrack),
            (controls.muteButton, .mute(true)), (controls.rateButton, .rate(1.25)),
        ]
        for (button, command) in expected {
            XCTAssertFalse(button.isHidden, "\(command)")
            button.mouseEntered(with: try event(.mouseMoved, button))
            XCTAssertTrue(button.isHovering, "\(command) has no hover state")
            button.mouseDown(with: try event(.leftMouseDown, button))
            button.mouseUp(with: try event(.leftMouseUp, button))
            XCTAssertEqual(sent.last, command)
            button.mouseExited(with: try event(.mouseMoved, button))
            XCTAssertFalse(button.isHovering)
            XCTAssertTrue(controls.hitTest(controls.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: controls.superview)) === button)
            XCTAssertFalse((button.accessibilityLabel() ?? "").isEmpty)
        }
        XCTAssertEqual(sent.count, expected.count)
    }

    func testAPressDraggedOffAControlDoesNothing() throws {
        let panel = panel(try playback())
        defer { panel.dismantle() }
        let button = panel.controls.closeButton
        panel.controls.onCommand = { XCTFail("sent \($0)") }
        button.mouseDown(with: try event(.leftMouseDown, button))
        button.mouseDragged(with: try event(.leftMouseDragged, button, x: 400))
        button.mouseUp(with: try event(.leftMouseUp, button, x: 400))
    }

    func testSkippingShowsTheNewTimeAtOnceAndStaysInsideTheVideo() throws {
        let panel = panel(try playback(["time": 4, "paused": true]))
        defer { panel.dismantle() }
        panel.controls.backButton.action?()
        XCTAssertEqual(panel.controls.playback.time, 0)
        panel.controls.forwardButton.action?()
        XCTAssertEqual(panel.controls.playback.time, 10)
    }

    func testDraggingTheScrubberSeeks() throws {
        let panel = panel(try playback(["paused": true]))
        defer { panel.dismantle() }
        let scrubber = panel.controls.scrubber
        var sent: [PictureInPictureControls.Command] = []
        panel.controls.onCommand = { sent.append($0) }
        scrubber.mouseDown(with: try event(.leftMouseDown, scrubber, x: 0))
        XCTAssertTrue(scrubber.isScrubbing)
        scrubber.mouseUp(with: try event(.leftMouseUp, scrubber, x: scrubber.bounds.width / 2))
        XCTAssertFalse(scrubber.isScrubbing)
        guard case .seek(let time)? = sent.last else { return XCTFail("no seek was sent") }
        XCTAssertEqual(time, 60, accuracy: 0.5)
    }

    func testReleasingTheScrubberOutsideTheWindowHidesTheControls() throws {
        let panel = panel(try playback())
        defer { panel.dismantle() }
        let scrubber = panel.controls.scrubber
        panel.controls.setShown(true)
        scrubber.mouseDown(with: try event(.leftMouseDown, scrubber, x: 10))
        panel.controls.mouseExited(with: try event(.mouseMoved, scrubber, x: 4000))
        XCTAssertTrue(panel.controls.isShown, "The controls stay for as long as the drag does.")
        panel.setFrameOrigin(NSPoint(x: NSEvent.mouseLocation.x + 5000, y: NSEvent.mouseLocation.y + 5000))
        scrubber.mouseUp(with: try event(.leftMouseUp, scrubber, x: 4000))
        XCTAssertFalse(panel.controls.isShown)
        XCTAssertFalse(panel.controls.isClockRunning)
    }

    func testAMutedTabCanBeUnmutedEvenWhenItsVideoDoesNotReportTheMute() throws {
        let panel = panel(try playback(["muted": false]))
        defer { panel.dismantle() }
        var sent: [PictureInPictureControls.Command] = []
        panel.controls.onCommand = { sent.append($0) }
        panel.controls.isTabMuted = true
        XCTAssertEqual(panel.controls.muteButton.accessibilityLabel(), "Unmute")
        panel.controls.muteButton.action?()
        XCTAssertEqual(sent, [.mute(false)])
    }

    func testNothingRunsWhileTheControlsAreHidden() throws {
        let panel = panel(try playback())
        defer { panel.dismantle() }
        XCTAssertFalse(panel.controls.isClockRunning, "A playing video nobody is pointing at must not wake Orbit.")
        panel.controls.setShown(true)
        XCTAssertTrue(panel.controls.isClockRunning)
        panel.controls.playback = try playback(["paused": true])
        XCTAssertFalse(panel.controls.isClockRunning)
        panel.controls.setShown(false)
        XCTAssertFalse(panel.controls.isClockRunning)
    }

    // MARK: Window

    func testTheWindowNeverTakesTheKeyboardAndFloatsOverEverySpace() throws {
        let panel = panel(try playback())
        defer { panel.dismantle() }
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        XCTAssertEqual(panel.level, .floating)
    }

    func testSizesKeepTheVideosShapeAndStayOnScreen() {
        let area = NSSize(width: 1440, height: 900)
        for aspect in [16.0 / 9, 4.0 / 3, 1, 9.0 / 16, 2.4] {
            for width in [10.0, 300, 900, 9000] {
                let size = PictureInPicturePanel.size(width: width, aspect: aspect, within: area)
                XCTAssertEqual(size.width / size.height, aspect, accuracy: 0.02)
                XCTAssertLessThanOrEqual(size.width, area.width)
                XCTAssertLessThanOrEqual(size.height, area.height)
            }
        }
    }

    func testResizingKeepsTheOppositeCornerStill() {
        let old = NSRect(x: 100, y: 100, width: 480, height: 270)
        let size = NSSize(width: 640, height: 360)
        XCTAssertEqual(PictureInPicturePanel.Corner.topLeft.anchored(size, to: old), NSPoint(x: 100, y: 10))
        XCTAssertEqual(PictureInPicturePanel.Corner.bottomRight.anchored(size, to: old), NSPoint(x: -60, y: 100))
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testTheWindowStaysWhereItIsLetGoAndOpensThereAgain
    func testTheWindowStaysWhereItIsLetGoAndOpensThereAgain() throws {
        let keys = ["pictureInPicture.width", "pictureInPicture.spot"]
        let saved = keys.map { OrbitDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { OrbitDefaults.standard.set(value, forKey: key) } }
        keys.forEach { OrbitDefaults.standard.removeObject(forKey: $0) }
        let visible = try XCTUnwrap(NSScreen.main).visibleFrame
        func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }

        for spot in [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.4, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0.97, y: 0.04)] {
            let panel = panel(try playback())
            panel.present()
            let place = PictureInPicturePanel.origin(at: spot, for: panel.frame.size, in: visible)
            panel.setFrameOrigin(place)
            panel.settle()
            wait()
            XCTAssertEqual(panel.frame.origin, place, "it moved after it was let go at \(spot)")
            panel.dismantle()

            let again = self.panel(try playback())
            again.present()
            XCTAssertEqual(again.frame.minX, place.x, accuracy: 1)
            XCTAssertEqual(again.frame.minY, place.y, accuracy: 1)
            again.dismantle()
        }

        let panel = panel(try playback())
        defer { panel.dismantle() }
        panel.present()
        // nothing is to the left of the leftmost screen
        let edge = try XCTUnwrap(NSScreen.screens.min { $0.frame.minX < $1.frame.minX }).visibleFrame
        let height = edge.midY.rounded()
        panel.setFrameOrigin(NSPoint(x: edge.minX - 100, y: height))
        panel.settle()
        wait()
        XCTAssertEqual(panel.frame.origin, NSPoint(x: edge.minX, y: height), "only the part off the screen comes back")
    }

    func testAWindowAcrossTwoScreensIsAllOnShow() {
        let screens = [NSRect(x: 0, y: 0, width: 1000, height: 800), NSRect(x: 1000, y: 0, width: 1000, height: 600)]
        XCTAssertTrue(PictureInPicturePanel.isCovered(NSRect(x: 800, y: 100, width: 480, height: 270), by: screens))
        XCTAssertFalse(PictureInPicturePanel.isCovered(NSRect(x: 800, y: 500, width: 480, height: 270), by: screens))
        XCTAssertFalse(PictureInPicturePanel.isCovered(NSRect(x: -10, y: 100, width: 480, height: 270), by: screens))
    }

    // read by eye: the controls as drawn, over grey in place of the video, which no capture can see.
    func testControlsDrawAtEverySize() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-pip", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, size) in [("regular", NSSize(width: 480, height: 270)), ("small", NSSize(width: 270, height: 152)), ("portrait", NSSize(width: 220, height: 391))] {
            let panel = panel(try playback(["time": 47, "paused": true]))
            defer { panel.dismantle() }
            panel.setContentSize(size)
            panel.videoHost.layer?.backgroundColor = NSColor.systemTeal.cgColor
            panel.controls.title = "How sundials keep time in winter"
            panel.controls.setTracks(previous: true, next: true)
            panel.controls.alphaValue = 1
            panel.controls.layoutSubtreeIfNeeded()
            panel.controls.forwardButton.mouseEntered(with: try event(.mouseMoved, panel.controls.forwardButton))
            panel.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let image = try XCTUnwrap(WindowPixelCapture.image(of: panel))
            XCTAssertGreaterThan(WindowPixelCapture.distinctSampledColours(of: image), 8, "\(name) drew nothing over the video")
            XCTAssertTrue(WindowPixelCapture.write(image, to: folder.appendingPathComponent("\(name).png")))
        }
    }
}
