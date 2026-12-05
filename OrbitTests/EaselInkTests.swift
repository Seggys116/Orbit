import AppKit
import PencilKit
import XCTest

// a pencilkit stroke drawn on iOS becomes the same drawing item the mac draws and syncs.
final class EaselInkTests: XCTestCase {

    func testViewPointsMapIntoCanvasSpace() {
        let origin = CGPoint(x: 100, y: 50)
        XCTAssertEqual(EaselInk.canvasPoint(CGPoint(x: 100, y: 50), viewportOrigin: origin, zoom: 2), .zero)
        XCTAssertEqual(EaselInk.canvasPoint(CGPoint(x: 300, y: 250), viewportOrigin: origin, zoom: 2), CGPoint(x: 100, y: 100))
    }

    func testDrawingFrameEnclosesThePointsWithPadding() throws {
        let color = ThemeColor(red: 0.2, green: 0.4, blue: 0.6)
        let drawing = try XCTUnwrap(EaselInk.drawing(
            viewPoints: [CGPoint(x: 20, y: 40), CGPoint(x: 60, y: 10), CGPoint(x: 120, y: 90)],
            color: color,
            viewWidth: 6,
            viewportOrigin: CGPoint(x: 20, y: 10),
            zoom: 2
        ))
        // canvas points are (0, 15), (20, 0), (50, 40); width 3 in canvas points, so the inset is 6 + 1.5.
        XCTAssertEqual(drawing.width, 3)
        XCTAssertEqual(drawing.frame, CGRect(x: -7.5, y: -7.5, width: 65, height: 55))
        XCTAssertEqual(drawing.points, [CGPoint(x: 7.5, y: 22.5), CGPoint(x: 27.5, y: 7.5), CGPoint(x: 57.5, y: 47.5)])
        XCTAssertEqual(drawing.color, color)
        guard case .drawing(let points, let storedColor, let width) = drawing.content else { return XCTFail("not a drawing") }
        XCTAssertEqual(points, drawing.points)
        XCTAssertEqual(storedColor, color)
        XCTAssertEqual(width, 3)
    }

    func testPencilKitStrokeBecomesASyncedDrawingItem() throws {
        let ink = PKInk(.pen, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        let samples = (0...10).map { index in
            PKStrokePoint(
                location: CGPoint(x: 10 + Double(index) * 10, y: 20),
                timeOffset: Double(index) * 0.01,
                size: CGSize(width: 4, height: 4),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: samples, creationDate: Date()))
        let drawing = try XCTUnwrap(EaselInk.drawing(from: stroke, viewportOrigin: .zero, zoom: 1))

        XCTAssertGreaterThan(drawing.points.count, 10)
        let absolute = drawing.points.map { CGPoint(x: $0.x + drawing.frame.minX, y: $0.y + drawing.frame.minY) }
        XCTAssertEqual(absolute.first?.x ?? 0, 10, accuracy: 1)
        XCTAssertEqual(absolute.last?.x ?? 0, 110, accuracy: 1)
        for point in absolute { XCTAssertEqual(point.y, 20, accuracy: 0.5) }
        XCTAssertEqual(drawing.color.red, 1, accuracy: 0.01)
        XCTAssertEqual(drawing.color.green, 0, accuracy: 0.01)
        XCTAssertGreaterThan(drawing.width, 0)
        XCTAssertTrue(drawing.frame.contains(CGRect(x: 10, y: 20, width: 100, height: 0)))

        // the item travels through sync as json and comes back the same.
        let item = EaselItem(frame: drawing.frame, content: drawing.content)
        let decoded = try JSONDecoder().decode(EaselItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded, item)
    }

    func testTapLeavesADot() throws {
        let ink = PKInk(.pen, color: .black)
        let point = PKStrokePoint(location: CGPoint(x: 5, y: 5), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: [point], creationDate: Date()))
        let drawing = try XCTUnwrap(EaselInk.drawing(from: stroke, viewportOrigin: .zero, zoom: 1))
        XCTAssertEqual(drawing.points.count, 2)
        XCTAssertEqual(drawing.points[0], drawing.points[1])
    }

    func testInkColourRoundTrips() {
        let color = ThemeColor(red: 0.1, green: 0.7, blue: 0.3, alpha: 1)
        let back = EaselInk.themeColor(EaselInk.inkColor(color))
        XCTAssertEqual(back.red, color.red, accuracy: 0.001)
        XCTAssertEqual(back.green, color.green, accuracy: 0.001)
        XCTAssertEqual(back.blue, color.blue, accuracy: 0.001)
    }
}
