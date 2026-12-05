import CoreGraphics
import Foundation
import PencilKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// turns a pencilkit stroke drawn over the canvas into the drawing item the mac stores: points relative to the item's
// frame, in canvas coordinates, with one colour and width. what the ink drew is what every device then draws.
nonisolated enum EaselInk {
    // room around the line inside the item's frame, as the mac leaves it.
    static let framePadding: CGFloat = 6
    // pencilkit's path is sampled this far apart, in the view's points.
    static let sampleSpacing: CGFloat = 2

    struct Drawing: Equatable {
        var frame: CGRect
        var points: [CGPoint]
        var color: ThemeColor
        var width: Double

        var content: EaselItem.Content { .drawing(points: points, color: color, width: width) }
    }

    // the canvas shows a point p at p * zoom + origin, so the view's point maps back the other way.
    static func canvasPoint(_ point: CGPoint, viewportOrigin: CGPoint, zoom: Double) -> CGPoint {
        let scale = CGFloat(max(zoom, 0.0001))
        return CGPoint(x: (point.x - viewportOrigin.x) / scale, y: (point.y - viewportOrigin.y) / scale)
    }

    static func drawing(from stroke: PKStroke, viewportOrigin: CGPoint, zoom: Double) -> Drawing? {
        var viewPoints: [CGPoint] = []
        var widths: [CGFloat] = []
        for sample in stroke.path.interpolatedPoints(by: .distance(sampleSpacing)) {
            viewPoints.append(sample.location.applying(stroke.transform))
            widths.append(sample.size.width)
        }
        guard let first = viewPoints.first else { return nil }
        // a tap leaves a single sample; the mac draws a line between points, so a dot is a line of no length.
        if viewPoints.count == 1 { viewPoints.append(first) }
        let averageWidth = widths.isEmpty ? 3 : widths.reduce(0, +) / CGFloat(widths.count)
        return drawing(
            viewPoints: viewPoints,
            color: themeColor(stroke.ink.color),
            viewWidth: Double(averageWidth),
            viewportOrigin: viewportOrigin,
            zoom: zoom
        )
    }

    static func drawing(
        viewPoints: [CGPoint],
        color: ThemeColor,
        viewWidth: Double,
        viewportOrigin: CGPoint,
        zoom: Double
    ) -> Drawing? {
        guard !viewPoints.isEmpty else { return nil }
        let canvas = viewPoints.map { canvasPoint($0, viewportOrigin: viewportOrigin, zoom: zoom) }
        let width = viewWidth / max(zoom, 0.0001)
        let inset = framePadding + CGFloat(width) / 2
        let minX = canvas.map(\.x).min() ?? 0
        let minY = canvas.map(\.y).min() ?? 0
        let maxX = canvas.map(\.x).max() ?? 0
        let maxY = canvas.map(\.y).max() ?? 0
        let frame = CGRect(x: minX - inset, y: minY - inset, width: (maxX - minX) + inset * 2, height: (maxY - minY) + inset * 2)
        let relative = canvas.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) }
        return Drawing(frame: frame, points: relative, color: color, width: width)
    }

    static func themeColor(_ color: PlatformInkColor) -> ThemeColor {
        #if os(macOS)
        let converted = color.usingColorSpace(.sRGB) ?? .black
        return ThemeColor(
            red: Double(converted.redComponent),
            green: Double(converted.greenComponent),
            blue: Double(converted.blueComponent),
            alpha: Double(converted.alphaComponent)
        )
        #else
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return ThemeColor(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
        #endif
    }

    static func inkColor(_ color: ThemeColor) -> PlatformInkColor {
        #if os(macOS)
        NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        #else
        UIColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        #endif
    }
}

#if os(macOS)
typealias PlatformInkColor = NSColor
#else
typealias PlatformInkColor = UIColor
#endif
