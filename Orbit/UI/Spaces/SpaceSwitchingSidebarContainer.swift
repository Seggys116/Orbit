import SwiftUI

// Paints no background: the window paints one, and WindowSpaceBackground crossfades it from the same SpaceSwitchState.
struct SpaceSwitchingSidebarContainer: View {
    @Environment(AppEnvironment.self) private var env

    var switching: SpaceSwitchState

    @State private var slots = SpacePanelSlots()

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeDragDisabled
    #endif

    private static let commitDistanceFraction: CGFloat = 0.3
    private static let commitVelocityFraction: CGFloat = 1.2
    static let prepareDistanceFraction: CGFloat = 0.15

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            // env.pagerSpaces: must not reveal another window's persistent Space.
            let orderedSpaces = env.pagerSpaces
            let activeIndex = orderedSpaces.firstIndex(where: { $0.id == env.activeSpace?.id })

            ZStack(alignment: .leading) {
                if let activeIndex {
                    ForEach(panels(in: orderedSpaces, activeIndex: activeIndex), id: \.key) { panel in
                        SpaceSidebarContent(space: panel.space)
                            .frame(width: width)
                            .modifier(SpacePanelOffset(
                                switching: switching,
                                position: panel.position,
                                width: width,
                                canRevealPrevious: activeIndex > 0,
                                canRevealNext: activeIndex < orderedSpaces.count - 1
                            ))
                            .transition(.identity)
                    }
                } else {
                    SidebarView()
                }
            }
            .clipped()
            .background(gestureCatcher(width: width, height: geo.size.height))
        }
        .onChange(of: env.activeSpace?.id) { _, id in
            if switching.isDragging, switching.originSpaceID != id { switching.cancelSwipe() }
        }
        .onChange(of: swipeIsSuppressed) { _, suppressed in if suppressed { switching.cancelSwipe() } }
        .onDisappear { switching.cancelSwipe() }
    }

    private struct Panel {
        var key: Int
        var space: Space
        var position: CGFloat
    }

    private func panels(in orderedSpaces: [Space], activeIndex: Int) -> [Panel] {
        var visible: [(space: Space, position: CGFloat)] = []
        if switching.isDragging, switching.revealsPrevious, activeIndex > 0 {
            visible.append((orderedSpaces[activeIndex - 1], -1))
        }
        visible.append((orderedSpaces[activeIndex], 0))
        if switching.isDragging, switching.revealsNext, activeIndex < orderedSpaces.count - 1 {
            visible.append((orderedSpaces[activeIndex + 1], 1))
        }
        let keys = slots.keys(for: visible.map { $0.space.id }, current: orderedSpaces[activeIndex].id)
        return zip(keys, visible).map { Panel(key: $0, space: $1.space, position: $1.position) }
    }

    // The Library owns horizontal scrolling (the Spaces section scrolls sideways), so the swipe between Spaces is off while it is open; the pager still switches.
    private var swipeIsSuppressed: Bool {
        #if DEBUG
        screenshotModeDragDisabled || env.isLibraryMode
        #else
        env.isLibraryMode
        #endif
    }

    @ViewBuilder
    private func gestureCatcher(width: CGFloat, height: CGFloat) -> some View {
        if swipeIsSuppressed {
            Color.clear.allowsHitTesting(false)
        } else {
            SpaceSwipeGestureCatcher(
                // A touch that turns out to be a vertical scroll never ends, so the swipe starts at its first sideways move.
                onBegin: {},
                onChange: { switching.follow($0, width: width, in: env) },
                onEnd: { switching.release(at: $0, velocity: $1, width: width, in: env) }
            )
            .frame(width: width, height: height)
        }
    }

    /// -1 = commit next (index increases), +1 = commit previous (index decreases), 0 = spring back; `nil` covers both "spring back" and "no such neighbour Space".
    static func commitDestinationIndex(
        finalTranslation: CGFloat,
        velocity: CGFloat,
        width: CGFloat,
        activeIndex: Int,
        spaceCount: Int
    ) -> Int? {
        guard width > 0 else { return nil }
        let distanceFraction = finalTranslation / width
        let velocityFraction = velocity / width

        var direction = 0
        if distanceFraction <= -commitDistanceFraction || velocityFraction <= -commitVelocityFraction {
            direction = -1
        } else if distanceFraction >= commitDistanceFraction || velocityFraction >= commitVelocityFraction {
            direction = 1
        }
        guard direction != 0 else { return nil }

        let destinationIndex = activeIndex - direction
        guard (0..<spaceCount).contains(destinationIndex) else { return nil }
        return destinationIndex
    }

    static func shouldApplySwipeDestination(activeSpaceIDAtCompletion: SpaceID?, originSpaceID: SpaceID) -> Bool {
        activeSpaceIDAtCompletion == originSpaceID
    }

    static func rubberBanded(_ raw: CGFloat, width: CGFloat, canRevealPrevious: Bool, canRevealNext: Bool) -> CGFloat {
        func damp(_ overflow: CGFloat) -> CGFloat {
            let c: CGFloat = 0.55
            let d = width
            let sign: CGFloat = overflow < 0 ? -1 : 1
            let magnitude = abs(overflow)
            return sign * (magnitude * c * d) / (d + c * magnitude)
        }

        if raw > 0, !canRevealPrevious {
            return damp(raw)
        }
        if raw < 0, !canRevealNext {
            return damp(raw)
        }
        return raw
    }
}

extension SpaceSwitchState {

    // Nil under Reduce Motion so the settle snaps; its completion still runs.
    private static var settleAnimation: Animation? {
        OrbitMotion.resolved(OrbitMotion.interactive, reduceMotion: OrbitMotion.prefersReducedMotion)
    }

    func follow(_ newTranslation: CGFloat, width: CGFloat, in env: AppEnvironment) {
        track(newTranslation, width: width, in: env)
        guard abs(newTranslation) >= width * SpaceSwitchingSidebarContainer.prepareDistanceFraction else { return }
        let orderedSpaces = env.pagerSpaces
        guard let activeIndex = orderedSpaces.firstIndex(where: { $0.id == env.activeSpace?.id }) else { return }
        let neighbour = newTranslation < 0 ? activeIndex + 1 : activeIndex - 1
        guard orderedSpaces.indices.contains(neighbour) else { return }
        prepare(orderedSpaces[neighbour].id, in: env)
    }

    func release(at finalTranslation: CGFloat, velocity: CGFloat, width: CGFloat, in env: AppEnvironment) {
        guard isDragging else { return }
        let orderedSpaces = env.pagerSpaces
        guard let activeIndex = orderedSpaces.firstIndex(where: { $0.id == env.activeSpace?.id }) else {
            cancelSwipe()
            return
        }

        let destinationIndex = SpaceSwitchingSidebarContainer.commitDestinationIndex(
            finalTranslation: finalTranslation,
            velocity: velocity,
            width: width,
            activeIndex: activeIndex,
            spaceCount: orderedSpaces.count
        )

        if let destinationIndex {
            let destination = orderedSpaces[destinationIndex]
            let originID = orderedSpaces[activeIndex].id
            let settleTarget: CGFloat = destinationIndex > activeIndex ? -width : width
            prepare(destination.id, in: env)
            reveal(toward: settleTarget)
            let settle = beginSettle { [weak env] in
                // A click (e.g. on the bottom pager) made while this settle animation ran must win: only apply the swipe's destination if nothing else already moved the active Space.
                guard let env, SpaceSwitchingSidebarContainer.shouldApplySwipeDestination(
                    activeSpaceIDAtCompletion: env.activeSpace?.id, originSpaceID: originID
                ) else { return }
                env.selectSpace(destination.id, animated: false)
            }
            withAnimation(Self.settleAnimation, completionCriteria: .logicallyComplete) {
                translation = settleTarget
            } completion: { [weak self] in
                self?.finishSettle(settle)
            }
        } else {
            let settle = beginSettle {}
            withAnimation(Self.settleAnimation, completionCriteria: .logicallyComplete) {
                translation = 0
            } completion: { [weak self] in
                self?.finishSettle(settle)
            }
        }
    }
}

private struct SpacePanelOffset: ViewModifier {
    var switching: SpaceSwitchState
    var position: CGFloat
    var width: CGFloat
    var canRevealPrevious: Bool
    var canRevealNext: Bool

    func body(content: Content) -> some View {
        content.offset(x: position * width + SpaceSwitchingSidebarContainer.rubberBanded(
            switching.translation,
            width: width,
            canRevealPrevious: canRevealPrevious,
            canRevealNext: canRevealNext
        ))
    }
}

final class SpacePanelSlots {
    private var keysBySpace: [SpaceID: Int] = [:]
    private var currentID: SpaceID?
    private var nextKey = 0

    func keys(for visible: [SpaceID], current: SpaceID) -> [Int] {
        var assigned = keysBySpace.filter { visible.contains($0.key) }
        if assigned[current] == nil, let currentID, !visible.contains(currentID) {
            assigned[current] = keysBySpace[currentID]
        }
        let result = visible.map { id -> Int in
            if let key = assigned[id] { return key }
            defer { nextKey += 1 }
            assigned[id] = nextKey
            return nextKey
        }
        keysBySpace = assigned
        currentID = current
        return result
    }
}
