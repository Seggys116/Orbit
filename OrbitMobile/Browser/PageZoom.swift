import SwiftUI

// the page between full screen (progress 0) and its card in the tab overview (progress 1). progress is the animated
// value, so the live page follows a finger or a spring frame by frame without its web view ever being rebuilt.
struct PageZoomEffect: ViewModifier, Animatable {
    var progress: CGFloat
    // where the page sits at rest, and where its card's thumbnail is, both in global coordinates.
    var source: CGRect
    var target: CGRect?
    var reduceMotion: Bool

    static let cardRadius: CGFloat = 18

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let geometry = geometry(at: p)
        content
            .clipShape(TopClip(height: geometry.clipHeight, cornerRadius: geometry.cornerRadius, isActive: p > 0))
            .scaleEffect(geometry.scale, anchor: .topLeading)
            .offset(geometry.offset)
            // a shadow under a page that is fading out would show through it and darken the card it is landing on,
            // which carries a shadow of its own.
            .shadow(color: .black.opacity(geometry.opacity < 1 ? 0 : 0.22 * Double(min(p * 3, 1))), radius: 18 * p, y: 6 * p)
            .opacity(geometry.opacity)
            // choosing a card changes both the tab and the card the page heads for in one animated update. only
            // progress may animate then: animating the geometry too would slide the page over from the old card,
            // and animating the page would crossfade it out of the old tab.
            .transaction { transaction in
                if transaction.growsPageFromCard { transaction.animation = nil }
            }
    }

    private struct Geometry {
        var scale: CGFloat = 1
        var offset: CGSize = .zero
        var clipHeight: CGFloat = .greatestFiniteMagnitude
        var cornerRadius: CGFloat = 0
        var opacity: Double = 1
    }

    private func geometry(at p: CGFloat) -> Geometry {
        guard p > 0, source.width > 0, source.height > 0 else { return Geometry() }
        if reduceMotion {
            return Geometry(opacity: Double(1 - p))
        }
        // a page with no card (pinned, a favorite, or a card not laid out yet) sinks toward the middle and fades.
        let card = target ?? CGRect(
            x: source.midX - source.width * 0.25,
            y: source.midY - source.height * 0.2,
            width: source.width * 0.5,
            height: source.height * 0.4
        )
        let width = lerp(source.width, card.width, p)
        let height = lerp(source.height, card.height, p)
        let scale = width / source.width
        let radius = lerp(0, Self.cardRadius, p)
        let opacity: Double
        if target == nil {
            opacity = Double(1 - p)
        } else {
            // the card underneath is solid by now and shows the same snapshot, so the live page steps away once it
            // sits on it. fading it instead would show the web view darkened at part opacity through the spring's
            // slow tail.
            opacity = p > 0.97 ? 0 : 1
        }
        return Geometry(
            scale: scale,
            offset: CGSize(width: lerp(0, card.minX - source.minX, p), height: lerp(0, card.minY - source.minY, p)),
            clipHeight: height / scale,
            cornerRadius: radius / scale,
            opacity: opacity
        )
    }
}

// the active tab's card stays out of sight while the page itself is travelling to or from it, and is fully there under
// the page for the last stretch, so the page fades out over a solid card rather than both being half see-through.
struct CardHandoffEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var isHandingOff: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        content.opacity(isHandingOff && p < 0.9 ? 0 : 1)
    }
}

// the tab overview behind the page: its backdrop arrives early so the shrinking page always has somewhere to land.
struct OverviewRevealEffect: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        // hidden, it still follows the tabs, but an animation nobody sees would redraw the whole screen every frame.
        let isHidden = progress <= 0
        content
            .transaction {
                guard isHidden else { return }
                $0.animation = nil
                $0.disablesAnimations = true
            }
            .opacity(Double(min(max(progress, 0) * 2.4, 1)))
    }
}

// a rounded rectangle cut from the top of the view, so the page can be cropped to its card's height without being
// laid out again at that height.
struct TopClip: Shape {
    var height: CGFloat
    var cornerRadius: CGFloat
    // at rest the page is not clipped at all, so a card's shadow and anything overhanging it stay whole.
    var isActive = true

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(height, cornerRadius) }
        set {
            height = newValue.first
            cornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        guard isActive else { return Path(rect.insetBy(dx: -4000, dy: -4000)) }
        let clipped = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(height, rect.height))
        let radius = min(cornerRadius, clipped.width / 2, clipped.height / 2)
        return Path(roundedRect: clipped, cornerRadius: max(radius, 0), style: .continuous)
    }
}

func lerp(_ from: CGFloat, _ to: CGFloat, _ t: CGFloat) -> CGFloat {
    from + (to - from) * t
}

enum PageAspectKey {
    static let fallback: CGFloat = 0.62
}

extension Transaction {
    // set when a card in the overview is chosen, so the page that grows out of it is that card's page from the start.
    @Entry var growsPageFromCard = false
}

extension EnvironmentValues {
    // set on the phone, where the page shrinks into the active card rather than the overview fading over it.
    @Entry var overviewZoomsIntoCards = false
    // width over height of the area a page is shown in on this device and orientation; tab cards take this shape so
    // a page shrinks into its card without changing its proportions.
    @Entry var pageAspect: CGFloat = PageAspectKey.fallback
}
