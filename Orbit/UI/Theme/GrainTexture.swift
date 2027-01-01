import CoreGraphics
import SwiftUI

enum GrainTexture {
    static let tile: CGImage? = generate(size: 256)

    // softened grey noise, computed directly: a core image context for one small tile stalled the first paint
    private static func generate(size: Int) -> CGImage? {
        var seed: UInt64 = 0x4F72_6269_7447_7261
        func random() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var value = seed
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }

        var grey = [Float](repeating: 0, count: size * size)
        var alpha = grey
        for index in grey.indices {
            let bits = random()
            let red = Float(bits & 0xFF) / 255
            let green = Float((bits >> 8) & 0xFF) / 255
            let blue = Float((bits >> 16) & 0xFF) / 255
            let coverage = Float((bits >> 24) & 0xFF) / 255
            grey[index] = 0.41 * coverage + 0.18 * (0.2125 * red + 0.7154 * green + 0.0721 * blue)
            alpha[index] = coverage
        }
        grey = softened(grey, size: size)
        alpha = softened(alpha, size: size)

        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixels = context.data?.bindMemory(to: UInt8.self, capacity: size * size * 4) else { return nil }
        for index in grey.indices {
            let alphaByte = UInt8((alpha[index] * 255).rounded())
            // premultiplied pixels cannot be brighter than they are opaque
            let level = min(alphaByte, UInt8((grey[index] * 255).rounded()))
            pixels[index * 4] = level
            pixels[index * 4 + 1] = level
            pixels[index * 4 + 2] = level
            pixels[index * 4 + 3] = alphaByte
        }
        return context.makeImage()
    }

    private static func softened(_ values: [Float], size: Int) -> [Float] {
        let weights: [Float] = [0.0062, 0.19621, 0.59518, 0.19621, 0.0062]
        func pass(_ input: [Float], step: (_ x: Int, _ y: Int, _ offset: Int) -> Int) -> [Float] {
            var output = [Float](repeating: 0, count: input.count)
            for y in 0..<size {
                for x in 0..<size {
                    var total: Float = 0
                    for offset in -2...2 { total += input[step(x, y, offset)] * weights[offset + 2] }
                    output[y * size + x] = min(total, 1)
                }
            }
            return output
        }
        let across = pass(values) { x, y, offset in y * size + min(max(x + offset, 0), size - 1) }
        return pass(across) { x, y, offset in min(max(y + offset, 0), size - 1) * size + x }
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
