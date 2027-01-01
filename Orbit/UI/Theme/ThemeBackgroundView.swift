import SwiftUI

enum OrbitWindowCoordinateSpace {
    static let name = "orbit.window"
}

// Falls back to its own bounds when the window coordinate space can't be resolved.
struct WindowSlicedThemeBackground: View {
    var theme: SpaceTheme
    var blur: Double = 0

    var body: some View {
        GeometryReader { proxy in
            let window = Self.windowBounds(proxy)

            ThemeBackgroundView(theme: theme, blur: blur)
                .frame(
                    width: window?.width ?? proxy.size.width,
                    height: window?.height ?? proxy.size.height
                )
                .offset(x: window?.minX ?? 0, y: window?.minY ?? 0)
        }
        .clipped() // the painted gradient is deliberately larger than this view
        .allowsHitTesting(false)
    }

    private static func windowBounds(_ proxy: GeometryProxy) -> CGRect? {
        if #available(macOS 15.0, *) {
            return proxy.bounds(of: .named(OrbitWindowCoordinateSpace.name))
        }
        let frame = proxy.frame(in: .named(OrbitWindowCoordinateSpace.name))
        return frame == .zero ? nil : frame
    }
}

struct ThemeBackgroundView: View {
    var theme: SpaceTheme
    var blur: Double = 0 // 0...1 gradient softness, from the theme editor's blur slider

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedTheme: SpaceTheme
    @State private var previousTheme: SpaceTheme?
    @State private var crossfadeProgress: Double = 1

    init(theme: SpaceTheme, blur: Double = 0) {
        self.theme = theme
        self.blur = blur
        _displayedTheme = State(initialValue: theme)
    }

    var body: some View {
        ZStack {
            // The outgoing layer stays opaque under the incoming one: fading both would dip coverage mid-crossfade.
            if let previousTheme, crossfadeProgress < 0.999 {
                layer(for: previousTheme)
            }
            layer(for: displayedTheme).opacity(crossfadeProgress)
        }
        .animation(OrbitThemeMotion.animation(reduceMotion: reduceMotion, token: OrbitMotion.quick), value: blur)
        .ignoresSafeArea()
        .onChange(of: theme) { oldValue, newValue in
            previousTheme = oldValue
            displayedTheme = newValue
            guard let animation = OrbitThemeMotion.animation(reduceMotion: reduceMotion) else {
                previousTheme = nil
                crossfadeProgress = 1
                return
            }
            crossfadeProgress = 0
            withAnimation(animation) { crossfadeProgress = 1 }
        }
        #if DEBUG
        .onAppear { ThemeSelfCheck.runOnce() }
        #endif
    }

    @ViewBuilder
    private func layer(for theme: SpaceTheme) -> some View {
        ZStack {
            ThemePaintView(theme: theme, colorScheme: colorScheme)
                .modifier(ThemeSoftening(blur: blur))
            GrainOverlay(
                opacity: theme.grain,
                isDarkSurface: theme.isDarkSurface(for: colorScheme),
                isOverOpaqueSurface: theme.paintsOpaqueSurface(blur: blur)
            )
        }
    }
}

private struct ThemeSoftening: ViewModifier {
    var blur: Double

    func body(content: Content) -> some View {
        if blur > 0.001 {
            content.blur(radius: CGFloat(blur * 46))
        } else {
            content
        }
    }
}

struct ThemePaintView: View {
    var theme: SpaceTheme
    var colorScheme: ColorScheme

    private var colors: [Color] {
        let adapted = theme.adaptedColors(for: colorScheme)
        return adapted.isEmpty ? [Color.gray] : adapted
    }

    var body: some View {
        switch theme.style {
        case .solid:
            colors[0]
        case .linear:
            LinearGradient(
                colors: colors.count > 1 ? colors : [colors[0], colors[0].opacity(0.7)],
                startPoint: rotatedStart(angle: theme.angle),
                endPoint: rotatedEnd(angle: theme.angle)
            )
        case .mesh:
            if colors.count >= 2 {
                if #available(macOS 15.0, *) {
                    MeshGradient(width: 3, height: 3, points: meshPoints(seed: theme.meshSeed), colors: meshColors(colors))
                } else {
                    LegacyMeshGradient(colors: colors, stopPositions: theme.stopPositions)
                }
            } else {
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func rotatedStart(angle: Double) -> UnitPoint {
        let radians = (angle - 90) * .pi / 180
        return UnitPoint(x: 0.5 - cos(radians) * 0.6, y: 0.5 - sin(radians) * 0.6)
    }

    private func rotatedEnd(angle: Double) -> UnitPoint {
        let radians = (angle - 90) * .pi / 180
        return UnitPoint(x: 0.5 + cos(radians) * 0.6, y: 0.5 + sin(radians) * 0.6)
    }

    // Corners never jitter and edges only jitter tangentially, so the mesh always fully covers the view with no seam.
    private func meshPoints(seed: UInt64) -> [SIMD2<Float>] {
        var generator = SeededGenerator(seed: seed)
        func tangentJitter() -> Float { Float.random(in: -0.14...0.14, using: &generator) }
        func centerJitter() -> Float { Float.random(in: -0.12...0.12, using: &generator) }

        // Row-major, 3 columns x 3 rows: index = row * 3 + col.
        return [
            SIMD2(0, 0), SIMD2(0.5 + tangentJitter(), 0), SIMD2(1, 0),
            SIMD2(0, 0.5 + tangentJitter()), SIMD2(0.5 + centerJitter(), 0.5 + centerJitter()), SIMD2(1, 0.5 + tangentJitter()),
            SIMD2(0, 1), SIMD2(0.5 + tangentJitter(), 1), SIMD2(1, 1),
        ]
    }

    // Falls back to plain cycling when stopPositions isn't set for colors.
    func meshColors(_ colors: [Color]) -> [Color] {
        guard
            let positions = theme.stopPositions,
            positions.count == colors.count,
            colors.count >= 2
        else {
            return (0..<9).map { colors[$0 % colors.count] }
        }

        // Avoids divide-by-zero when a grid point lands exactly on a stop.
        let softening = 0.02

        let components = colors.map(\.srgbComponents)

        return (0..<9).map { index in
            let point = (x: Double(index % 3) / 2, y: Double(index / 3) / 2)

            let weights = positions.map { stop -> Double in
                let dx = point.x - stop.x
                let dy = point.y - stop.y
                let distanceSquared = dx * dx + dy * dy
                return 1 / (distanceSquared + softening)
            }
            let totalWeight = weights.reduce(0, +)

            var red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0
            for (component, weight) in zip(components, weights) {
                let normalized = weight / totalWeight
                red += component.red * normalized
                green += component.green * normalized
                blue += component.blue * normalized
                alpha += component.alpha * normalized
            }

            return Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
        }
    }
}

// Layered radial gradients centred on the same stop positions MeshGradient
// would use, for macOS versions below the one that ships MeshGradient.
struct LegacyMeshGradient: View {
    var colors: [Color]
    var stopPositions: [ThemeStopPosition]?

    var body: some View {
        GeometryReader { proxy in
            let radius = max(proxy.size.width, proxy.size.height) * 0.75
            ZStack {
                colors[0]
                ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                    RadialGradient(
                        colors: [color, color.opacity(0)],
                        center: unitPoint(for: index),
                        startRadius: 0,
                        endRadius: radius
                    )
                }
            }
        }
    }

    private func unitPoint(for index: Int) -> UnitPoint {
        if let stopPositions, stopPositions.indices.contains(index) {
            let stop = stopPositions[index]
            return UnitPoint(x: stop.x, y: stop.y)
        }
        let count = max(colors.count, 1)
        let angle = Double(index) / Double(count) * 2 * .pi - .pi / 2
        return UnitPoint(x: 0.5 + cos(angle) * 0.5, y: 0.5 + sin(angle) * 0.5)
    }
}

extension SpaceTheme {
    private static let legacyDefaultPalette: [ThemeColor] = [
        ThemeColor(red: 0.36, green: 0.42, blue: 0.95),
        ThemeColor(red: 0.62, green: 0.38, blue: 0.92),
        ThemeColor(red: 0.94, green: 0.47, blue: 0.66),
    ]

    // Migrates the old vivid default to the new dark one at display time, rather than rewriting state.json.
    var resolvedPalette: [ThemeColor] {
        colors == SpaceTheme.legacyDefaultPalette ? SpaceTheme.defaultPalette : colors
    }

    var meshSeed: UInt64 {
        var hasher = Hasher()
        hasher.combine(resolvedPalette)
        hasher.combine(angle)
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

    func adaptedColors(for scheme: ColorScheme) -> [Color] {
        let base = resolvedPalette.map { Color($0.nsColor) }
        guard followsSystemAppearance else { return base }
        switch scheme {
        case .dark:
            return base.map { $0.blended(with: .black, fraction: 0.04) }
        default:
            return base.map { $0.blended(with: .white, fraction: 0.06) }
        }
    }

    var isDarkSurface: Bool {
        (resolvedPalette.first ?? SpaceTheme.defaultPalette[0]).luminance <= 0.55
    }

    func paintsOpaqueSurface(blur: Double) -> Bool {
        let palette = resolvedPalette
        return blur <= 0 && palette.allSatisfy { $0.alpha >= 1 } && (style != .linear || palette.count > 1)
    }

    // As isDarkSurface, but against the painted (appearance-adapted) surface.
    func isDarkSurface(for scheme: ColorScheme) -> Bool {
        guard let first = adaptedColors(for: scheme).first else { return isDarkSurface }
        return first.approximateLuminance <= 0.55
    }

    var readableForeground: Color {
        isDarkSurface ? Color.white.opacity(0.90) : Color.black.opacity(0.82)
    }

    var readableSecondaryForeground: Color {
        isDarkSurface ? Color.white.opacity(0.55) : Color.black.opacity(0.50)
    }
}

extension Color {
    func blended(with other: Color, fraction: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .black
        let t = CGFloat(fraction)
        return Color(
            red: Double(a.redComponent * (1 - t) + b.redComponent * t),
            green: Double(a.greenComponent * (1 - t) + b.greenComponent * t),
            blue: Double(a.blueComponent * (1 - t) + b.blueComponent * t),
            opacity: Double(a.alphaComponent)
        )
    }

    var approximateLuminance: Double {
        let rgb = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return 0.2126 * Double(rgb.redComponent) + 0.7152 * Double(rgb.greenComponent) + 0.0722 * Double(rgb.blueComponent)
    }

    var srgbComponents: (red: Double, green: Double, blue: Double, alpha: Double) {
        let rgb = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return (
            Double(rgb.redComponent),
            Double(rgb.greenComponent),
            Double(rgb.blueComponent),
            Double(rgb.alphaComponent)
        )
    }
}


private struct OrbitSpaceThemeKey: EnvironmentKey {
    static let defaultValue: SpaceTheme? = nil
}

private struct OrbitControlPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var orbitSpaceTheme: SpaceTheme? {
        get { self[OrbitSpaceThemeKey.self] }
        set { self[OrbitSpaceThemeKey.self] = newValue }
    }

    var orbitControlPressed: Bool {
        get { self[OrbitControlPressedKey.self] }
        set { self[OrbitControlPressedKey.self] = newValue }
    }
}

struct SpaceThemeChrome: Equatable {
    var foreground: Color
    var secondaryForeground: Color
    var restFill: Color
    var hoverFill: Color
    var pressedFill: Color
    var border: Color
    var divider: Color
    var surface: Color
    var accent: Color
    var accentContrast: Color
    var disabledOpacity: Double

    static let pressedFillMultiplier: Double = 1.6

    init(theme: SpaceTheme, colorScheme: ColorScheme) {
        let readable = theme.readableForeground
        foreground = readable
        secondaryForeground = theme.readableSecondaryForeground
        restFill = readable.opacity(OrbitMetrics.sidebarActiveRowOpacity)
        hoverFill = readable.opacity(OrbitMetrics.miniPlayerSurfaceOpacity)
        pressedFill = readable.opacity(OrbitMetrics.miniPlayerSurfaceOpacity * Self.pressedFillMultiplier)
        border = readable.opacity(OrbitMetrics.cardBorderOpacity)
        divider = readable.opacity(OrbitMetrics.sidebarDividerOpacity)
        let base = (theme.adaptedColors(for: colorScheme).first ?? Color(theme.primary.nsColor)).srgbComponents
        let opaqueSurface = Color(.sRGB, red: base.red, green: base.green, blue: base.blue, opacity: 1)
        surface = opaqueSurface
        accent = theme.isDarkSurface ? Color.white : Color.black
        accentContrast = opaqueSurface
        disabledOpacity = OrbitMetrics.contextMenuDisabledOpacity
    }
}

enum OrbitThemeMotion {
    /// nil under Reduce Motion, so a theme change snaps instead of crossfading.
    static func animation(reduceMotion: Bool, token: Animation = OrbitMotion.dramatic) -> Animation? {
        reduceMotion ? nil : token
    }
}

private struct OrbitThemeAnimationModifier<Value: Equatable>: ViewModifier {
    var value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(OrbitThemeMotion.animation(reduceMotion: reduceMotion), value: value)
    }
}

extension View {
    func orbitThemeAnimation<Value: Equatable>(value: Value) -> some View {
        modifier(OrbitThemeAnimationModifier(value: value))
    }
}

@MainActor
final class OrbitMenuThemeSource {
    static let shared = OrbitMenuThemeSource()
    private init() {}

    var provider: (() -> SpaceTheme?)?

    var theme: SpaceTheme? { provider?() }
}

// Tiny deterministic RNG so mesh jitter is stable per-theme.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
