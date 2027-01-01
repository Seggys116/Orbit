import CoreGraphics
import SwiftUI

// the same mesh, jitter seed and grain the mac sidebar paints, so a space reads identically on every device.
struct SpaceBackdrop: View {
    var theme: SpaceTheme

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            SpacePaint(theme: theme, colorScheme: colorScheme)
            SpaceGrain(opacity: theme.grain, isDarkSurface: theme.isDarkSurface(for: colorScheme))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct SpacePaint: View {
    var theme: SpaceTheme
    var colorScheme: ColorScheme

    private var colors: [Color] {
        let adapted = theme.adaptedColors(for: colorScheme).map(\.color)
        return adapted.isEmpty ? [Color.gray] : adapted
    }

    var body: some View {
        switch theme.style {
        case .solid:
            colors[0]
        case .linear:
            LinearGradient(
                colors: colors.count > 1 ? colors : [colors[0], colors[0].opacity(0.7)],
                startPoint: rotatedPoint(angle: theme.angle, sign: -1),
                endPoint: rotatedPoint(angle: theme.angle, sign: 1)
            )
        case .mesh:
            if colors.count >= 2 {
                MeshGradient(width: 3, height: 3, points: meshPoints(seed: theme.meshSeed), colors: meshColors())
            } else {
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func rotatedPoint(angle: Double, sign: Double) -> UnitPoint {
        let radians = (angle - 90) * .pi / 180
        return UnitPoint(x: 0.5 + sign * cos(radians) * 0.6, y: 0.5 + sign * sin(radians) * 0.6)
    }

    // corners never jitter and edges only jitter tangentially, so the mesh always covers the view.
    private func meshPoints(seed: UInt64) -> [SIMD2<Float>] {
        var generator = SpaceSeededGenerator(seed: seed)
        func tangentJitter() -> Float { Float.random(in: -0.14...0.14, using: &generator) }
        func centerJitter() -> Float { Float.random(in: -0.12...0.12, using: &generator) }
        return [
            SIMD2(0, 0), SIMD2(0.5 + tangentJitter(), 0), SIMD2(1, 0),
            SIMD2(0, 0.5 + tangentJitter()), SIMD2(0.5 + centerJitter(), 0.5 + centerJitter()), SIMD2(1, 0.5 + tangentJitter()),
            SIMD2(0, 1), SIMD2(0.5 + tangentJitter(), 1), SIMD2(1, 1),
        ]
    }

    private func meshColors() -> [Color] {
        let adapted = theme.adaptedColors(for: colorScheme)
        guard let positions = theme.stopPositions, positions.count == adapted.count, adapted.count >= 2 else {
            let plain = colors
            return (0..<9).map { plain[$0 % plain.count] }
        }
        let softening = 0.02
        return (0..<9).map { index in
            let point = (x: Double(index % 3) / 2, y: Double(index / 3) / 2)
            let weights = positions.map { stop -> Double in
                let dx = point.x - stop.x
                let dy = point.y - stop.y
                return 1 / (dx * dx + dy * dy + softening)
            }
            let total = weights.reduce(0, +)
            var red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0
            for (component, weight) in zip(adapted, weights) {
                let share = weight / total
                red += component.red * share
                green += component.green * share
                blue += component.blue * share
                alpha += component.alpha * share
            }
            return Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
        }
    }
}

struct SpaceGrain: View {
    var opacity: Double
    var isDarkSurface: Bool

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            if let tile = SpaceGrainTile.image, opacity > 0.001 {
                Image(decorative: tile, scale: displayScale, orientation: .up)
                    .resizable(resizingMode: .tile)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blendMode(isDarkSurface ? .screen : .overlay)
                    .opacity(min(max(opacity, 0), 1) * (isDarkSurface ? 0.11 : 0.16))
            }
        }
        .allowsHitTesting(false)
    }
}

enum SpaceGrainTile {
    static let image: CGImage? = {
        let size = 256
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var generator = SpaceSeededGenerator(seed: 0x4F72_6269_7447_7261)
        var rows = [SIMD2<Int32>](repeating: .zero, count: size * 3)
        func noise() -> SIMD2<Int32> {
            let bits = generator.next()
            let red = Int32(bits & 255)
            let green = Int32((bits >> 8) & 255)
            let blue = Int32((bits >> 16) & 255)
            let alpha = Int32((bits >> 24) & 255)
            // luminance at 0.18 contrast around premultiplied middle grey, in 8.8 fixed point
            let grey = 105 * alpha + 10 * red + 33 * green + 3 * blue
            return SIMD2(grey, alpha * 256)
        }

        // separable [1, 3, 1] blur with just three scanlines resident
        for y in 0...size {
            let row = (y % 3) * size
            if y < size {
                var center = noise()
                var left = center
                for x in 0..<size {
                    let right = x + 1 < size ? noise() : center
                    rows[row + x] = left &+ (center &* 3) &+ right
                    left = center
                    center = right
                }
            }
            guard y > 0 else { continue }
            let middle = ((y - 1) % 3) * size
            let above = y == 1 ? middle : ((y - 2) % 3) * size
            let below = y == size ? middle : row
            for x in 0..<size {
                let value = rows[above + x] &+ (rows[middle + x] &* 3) &+ rows[below + x]
                let alpha = UInt8((value.y + 3200) / 6400)
                let grey = min(alpha, UInt8((value.x + 3200) / 6400))
                let offset = ((y - 1) * size + x) * 4
                pixels[offset] = grey
                pixels[offset + 1] = grey
                pixels[offset + 2] = grey
                pixels[offset + 3] = alpha
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }()
}

struct SpaceSeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

extension ThemeColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    func blended(with other: ThemeColor, fraction t: Double) -> ThemeColor {
        ThemeColor(
            red: red * (1 - t) + other.red * t,
            green: green * (1 - t) + other.green * t,
            blue: blue * (1 - t) + other.blue * t,
            alpha: alpha
        )
    }

    static let black = ThemeColor(red: 0, green: 0, blue: 0)
    static let white = ThemeColor(red: 1, green: 1, blue: 1)
}

extension SpaceTheme {
    private static let legacyDefaultPalette: [ThemeColor] = [
        ThemeColor(red: 0.36, green: 0.42, blue: 0.95),
        ThemeColor(red: 0.62, green: 0.38, blue: 0.92),
        ThemeColor(red: 0.94, green: 0.47, blue: 0.66),
    ]

    var resolvedPalette: [ThemeColor] {
        colors == SpaceTheme.legacyDefaultPalette ? SpaceTheme.defaultPalette : colors
    }

    var meshSeed: UInt64 {
        var hasher = Hasher()
        hasher.combine(resolvedPalette)
        hasher.combine(angle)
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

    func adaptedColors(for scheme: ColorScheme) -> [ThemeColor] {
        guard followsSystemAppearance else { return resolvedPalette }
        switch scheme {
        case .dark: return resolvedPalette.map { $0.blended(with: .black, fraction: 0.04) }
        default: return resolvedPalette.map { $0.blended(with: .white, fraction: 0.06) }
        }
    }

    func isDarkSurface(for scheme: ColorScheme) -> Bool {
        (adaptedColors(for: scheme).first ?? SpaceTheme.defaultPalette[0]).luminance <= 0.55
    }

    func surface(for scheme: ColorScheme) -> Color {
        (adaptedColors(for: scheme).first ?? primary).opaque.color
    }

    func chrome(for scheme: ColorScheme) -> SpaceChrome {
        SpaceChrome(isDark: isDarkSurface(for: scheme), surface: surface(for: scheme))
    }
}

// foreground and fill colours that read on top of a space's painted surface.
struct SpaceChrome: Equatable {
    var isDark: Bool
    var surface: Color

    var foreground: Color { isDark ? .white.opacity(0.92) : .black.opacity(0.84) }
    var secondary: Color { isDark ? .white.opacity(0.58) : .black.opacity(0.52) }
    var tertiary: Color { isDark ? .white.opacity(0.36) : .black.opacity(0.30) }
    var rowFill: Color { isDark ? .white.opacity(0.10) : .black.opacity(0.06) }
    var selectedFill: Color { isDark ? .white.opacity(0.20) : .white.opacity(0.72) }
    var hairline: Color { isDark ? .white.opacity(0.12) : .black.opacity(0.08) }
    var colorScheme: ColorScheme { isDark ? .dark : .light }
}
