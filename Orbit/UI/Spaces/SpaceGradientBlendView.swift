import SwiftUI

struct SpaceGradientBlendView: View {
    var theme: SpaceTheme
    var opacity: Double
    var blur: Double = 0

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            ThemePaintView(theme: theme, colorScheme: colorScheme)
                .blur(radius: CGFloat(blur * 46))
            GrainOverlay(
                opacity: theme.grain,
                isDarkSurface: theme.isDarkSurface(for: colorScheme),
                isOverOpaqueSurface: theme.paintsOpaqueSurface(blur: blur)
            )
        }
        .opacity(opacity)
        .allowsHitTesting(false)
    }
}

struct WindowSpaceBackground: View {
    @Environment(AppEnvironment.self) private var env
    var switching: SpaceSwitchState

    var body: some View {
        Group {
            if switching.isDragging, let stops = swipeStops {
                SpaceSwipeBlendView(
                    translation: switching.translation,
                    width: switching.width,
                    isDragging: true,
                    current: stops.current,
                    previous: stops.previous,
                    next: stops.next
                )
            } else if let space = env.activeSpace {
                ThemeBackgroundView(theme: space.theme, blur: SpaceVisualPrefsStore.shared.blur(for: space.id))
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .opacity(OrbitAcrylic.windowTintOpacity)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var swipeStops: (current: SpaceSwipeBlend.Stop, previous: SpaceSwipeBlend.Stop?, next: SpaceSwipeBlend.Stop?)? {
        let spaces = env.pagerSpaces
        guard let index = spaces.firstIndex(where: { $0.id == env.activeSpace?.id }) else { return nil }
        func stop(_ index: Int) -> SpaceSwipeBlend.Stop? {
            guard spaces.indices.contains(index) else { return nil }
            return SpaceSwipeBlend.Stop(theme: spaces[index].theme, blur: SpaceVisualPrefsStore.shared.blur(for: spaces[index].id))
        }
        guard let current = stop(index) else { return nil }
        return (current, stop(index - 1), stop(index + 1))
    }
}
