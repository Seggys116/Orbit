import CoreGraphics
import Foundation
import XCTest

final class FloatingVideoTests: XCTestCase {
    private let layout = FloatingVideoGeometry(area: CGRect(x: 80, y: 50, width: 600, height: 400), exclusions: [])

    func testReleaseVelocityCanCrossBothMidlines() {
        let center = CGPoint(x: 335, y: 285)
        XCTAssertEqual(layout.corner(center: center, velocity: .zero), .init(right: false, bottom: true))
        XCTAssertEqual(layout.corner(center: center, velocity: CGPoint(x: 450, y: -320)), .init(right: true, bottom: false))
    }

    func testSizeAndPositionStayInsideAvailableArea() {
        let small = layout.size(width: 20, aspect: 16.0 / 9)
        XCTAssertTrue(abs(small.width - 132 * 16.0 / 9) < 0.001)
        XCTAssertTrue(small.height >= 132)
        let large = layout.size(width: 1500, aspect: 0.75)
        XCTAssertEqual(large, CGSize(width: 300, height: 400))
        let placed = layout.frame(size: large, at: .init(right: true, bottom: true))
        XCTAssertTrue(layout.area.contains(placed))
        XCTAssertEqual(placed.maxX, layout.area.maxX)
        XCTAssertEqual(placed.maxY, layout.area.maxY)
    }

    func testCornerAvoidsCamera() {
        var geometry = layout
        let camera = CGRect(x: 630, y: 40, width: 42, height: 45)
        geometry.exclusions = [camera]
        let frame = geometry.frame(size: CGSize(width: 240, height: 135), at: .init(right: true, bottom: false))
        XCTAssertTrue(geometry.area.contains(frame))
        XCTAssertTrue(!frame.intersects(camera))
        XCTAssertEqual(frame.minY, camera.maxY + 8)
    }

    func testPageTransformCropsTheVideoWithoutDistortion() {
        let video = CGRect(x: 60, y: 240, width: 640, height: 360)
        let target = CGRect(x: 50, y: 30, width: 320, height: 180)
        let transform = FloatingVideoGeometry.transform(from: video, to: target)
        XCTAssertEqual(video.applying(transform), target)
        XCTAssertEqual(transform.a, transform.d)
        let square = CGRect(x: 0, y: 0, width: 320, height: 320)
        let fitted = video.applying(FloatingVideoGeometry.transform(from: video, to: square))
        XCTAssertEqual(fitted, CGRect(x: 0, y: 70, width: 320, height: 180))
    }

    func testPlaybackDecodesAndExtrapolatesUntilTheEnd() throws {
        let date = Date(timeIntervalSince1970: 500)
        let message: [String: Any] = ["time": 2.5, "duration": 10, "rate": 1.5, "paused": false, "muted": true]
        let playback = try XCTUnwrap(PictureInPicturePlayback(message: message, at: date))
        XCTAssertTrue(playback.isMuted)
        XCTAssertEqual(playback.span, 0...10)
        XCTAssertEqual(playback.time(at: date.addingTimeInterval(-1)), 2.5)
        XCTAssertEqual(playback.time(at: date.addingTimeInterval(2)), 5.5)
        XCTAssertEqual(playback.time(at: date.addingTimeInterval(8)), 10)
        XCTAssertEqual(PictureInPicturePlayback.clock(3704.5), "1:01:44")
    }

    func testPausedAndWaitingStreamsKeepTheirReportedTime() throws {
        for key in ["paused", "waiting", "ended"] {
            let message: [String: Any] = ["time": 301, "duration": NSNull(), "start": 250, "end": 340, key: true]
            let playback = try XCTUnwrap(PictureInPicturePlayback(message: message, at: Date(timeIntervalSince1970: 10)))
            XCTAssertTrue(playback.isLive)
            XCTAssertEqual(playback.span, 250...340)
            XCTAssertEqual(playback.time(at: Date(timeIntervalSince1970: 20)), 301)
        }
    }
}
