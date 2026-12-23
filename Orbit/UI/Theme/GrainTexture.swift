import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

enum GrainTexture {
    static let tile: CGImage? = generate(size: 256)

    // Software, not GPU: a one-time 256x256 tile isn't worth a slow Metal device negotiation.
    private static func generate(size: Int) -> CGImage? {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .useSoftwareRenderer: true])
        let generator = CIFilter.randomGenerator()
        guard let noise = generator.outputImage else { return nil }

        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let cropped = noise.cropped(to: rect)

        let controls = CIFilter.colorControls()
        controls.inputImage = cropped
        controls.saturation = 0
        controls.brightness = 0
        controls.contrast = 0.18

        let clamped = (controls.outputImage ?? cropped).clampedToExtent() // avoids sampling transparent tile edges
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = clamped
        blur.radius = 0.6

        guard let softened = blur.outputImage?.cropped(to: rect) else {
            return context.createCGImage(controls.outputImage ?? cropped, from: rect)
        }
        return context.createCGImage(softened, from: rect)
    }

    // Screening grey noise over an opaque surface equals drawing white at the noise's own brightness.
    static let screenedTile: CGImage? = tile.flatMap(whiteAtOwnBrightness)

    private static func whiteAtOwnBrightness(_ image: CGImage) -> CGImage? {
        let byteCount = image.width * image.height * 4
        let imageSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let space = imageSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: image.width,
                  height: image.height,
                  bitsPerComponent: 8,
                  bytesPerRow: image.width * 4,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let pixels = context.data?.bindMemory(to: UInt8.self, capacity: byteCount) else { return nil }
        for offset in stride(from: 0, to: byteCount, by: 4) {
            let brightness = pixels[offset]
            pixels[offset + 1] = brightness
            pixels[offset + 2] = brightness
            pixels[offset + 3] = brightness
        }
        return context.makeImage()
    }
}

struct GrainOverlay: View {
    var opacity: Double

    // Not `\.colorScheme`: a theme's colour can be dark in Light Mode.
    var isDarkSurface: Bool = true

    var isOverOpaqueSurface: Bool = false

    @Environment(\.displayScale) private var displayScale

    private var drawing: (tile: CGImage?, blend: BlendMode) {
        guard isDarkSurface else { return (GrainTexture.tile, .overlay) }
        if isOverOpaqueSurface, let screened = GrainTexture.screenedTile { return (screened, .normal) }
        return (GrainTexture.tile, .screen)
    }

    private static let maximumAlphaDark = 0.11
    private static let maximumAlphaLight = 0.16

    var body: some View {
        GeometryReader { proxy in
            let drawing = self.drawing
            if let cgImage = drawing.tile, opacity > 0.001 {
                Image(decorative: cgImage, scale: displayScale, orientation: .up)
                    .resizable(resizingMode: .tile)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blendMode(drawing.blend)
                    .opacity(min(max(opacity, 0), 1) * (isDarkSurface ? Self.maximumAlphaDark : Self.maximumAlphaLight))
                    .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(false)
    }
}
