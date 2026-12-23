import SwiftUI

/// One window's Space switch in progress. Only the views that move with the finger read `translation`.
@MainActor
@Observable
final class SpaceSwitchState {
    var translation: CGFloat = 0
    private(set) var width: CGFloat = 1
    private(set) var isDragging = false
    private(set) var revealsPrevious = false
    private(set) var revealsNext = false

    @ObservationIgnored private(set) var originSpaceID: SpaceID?
    @ObservationIgnored private var isTracking = false
    @ObservationIgnored private var preparedSpaceIDs: Set<SpaceID> = []
    @ObservationIgnored private var pendingSettle: (() -> Void)?
    @ObservationIgnored private var settleCount = 0

    // -1...1, negative revealing next, positive previous, 0 at rest.
    var fraction: CGFloat { translation / width }

    // MARK: - Drag and settle

    func track(_ newTranslation: CGFloat, width newWidth: CGFloat, in env: AppEnvironment) {
        if !isTracking {
            finishPendingSettle()
            isTracking = true
            originSpaceID = env.activeSpace?.id
            preparedSpaceIDs = []
        }
        if width != newWidth { width = newWidth }
        if !isDragging { isDragging = true }
        if translation != newTranslation { translation = newTranslation }
        reveal(toward: newTranslation)
    }

    func reveal(toward direction: CGFloat) {
        if direction > 0, !revealsPrevious { revealsPrevious = true }
        if direction < 0, !revealsNext { revealsNext = true }
    }

    func beginSettle(apply: @escaping () -> Void) -> Int {
        isTracking = false
        settleCount += 1
        pendingSettle = apply
        return settleCount
    }

    func finishSettle(_ id: Int) {
        guard id == settleCount else { return }
        finishPendingSettle()
    }

    func cancelSwipe() {
        pendingSettle = nil
        isTracking = false
        rest()
    }

    private func finishPendingSettle() {
        guard let apply = pendingSettle else { return }
        pendingSettle = nil
        apply()
        rest()
    }

    private func rest() {
        if translation != 0 { translation = 0 }
        if isDragging { isDragging = false }
        if revealsPrevious { revealsPrevious = false }
        if revealsNext { revealsNext = false }
    }

    // MARK: - Getting the destination ready

    func prepare(_ spaceID: SpaceID, in env: AppEnvironment) {
        guard spaceID != env.activeSpace?.id, preparedSpaceIDs.insert(spaceID).inserted,
              let tabID = env.activeTab(in: spaceID)?.id else { return }
        env.warmTab(tabID)
    }

    func prepareAfterRest(on spaceID: SpaceID, in env: AppEnvironment) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: TabHoverIntent.restDelay)
            guard !Task.isCancelled, let self, !self.isDragging else { return }
            self.preparedSpaceIDs = []
            self.prepare(spaceID, in: env)
        }
    }
}

// nil means no drag in progress.
struct SpaceSwipeBlend: Equatable, Sendable {
    var currentTheme: SpaceTheme
    var currentBlur: Double
    var incomingTheme: SpaceTheme?
    var incomingBlur: Double = 0
    var incomingWeight: Double = 0
}

extension SpaceSwipeBlend {
    struct Stop: Equatable, Sendable {
        var theme: SpaceTheme
        var blur: Double
    }

    static func make(
        translation: CGFloat,
        width: CGFloat,
        isDragging: Bool,
        current: Stop?,
        previous: Stop?,
        next: Stop?
    ) -> SpaceSwipeBlend? {
        guard isDragging, width > 0, let current else { return nil }

        var blend = SpaceSwipeBlend(currentTheme: current.theme, currentBlur: current.blur)
        let fraction = min(max(translation / width, -1), 1)
        if fraction > 0, let previous {
            blend.incomingTheme = previous.theme
            blend.incomingBlur = previous.blur
            blend.incomingWeight = Double(fraction)
        } else if fraction < 0, let next {
            blend.incomingTheme = next.theme
            blend.incomingBlur = next.blur
            blend.incomingWeight = Double(-fraction)
        }
        return blend
    }
}

// Animatable so the blend follows the sliding panel through the settle instead of jumping to its end state.
struct SpaceSwipeBlendView: View, Animatable {
    var translation: CGFloat
    var width: CGFloat
    var isDragging: Bool
    var current: SpaceSwipeBlend.Stop?
    var previous: SpaceSwipeBlend.Stop?
    var next: SpaceSwipeBlend.Stop?

    var animatableData: CGFloat {
        get { translation }
        set { translation = newValue }
    }

    var blend: SpaceSwipeBlend? {
        SpaceSwipeBlend.make(
            translation: translation,
            width: width,
            isDragging: isDragging,
            current: current,
            previous: previous,
            next: next
        )
    }

    var body: some View {
        ZStack {
            if let blend {
                SpaceGradientBlendView(theme: blend.currentTheme, opacity: 1, blur: blend.currentBlur)
                if let incomingTheme = blend.incomingTheme {
                    SpaceGradientBlendView(
                        theme: incomingTheme,
                        opacity: blend.incomingWeight,
                        blur: blend.incomingBlur
                    )
                }
            }
        }
    }
}
