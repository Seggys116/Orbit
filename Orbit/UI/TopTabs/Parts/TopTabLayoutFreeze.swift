import SwiftUI

@MainActor
@Observable
final class TopTabLayoutFreeze {
    struct Snapshot: Equatable {
        var width: CGFloat
        var columns: Int
        var scrollOffset: CGFloat
        var height: CGFloat
        var slots: Int
        var currentID: TabID?
        var spacing: CGFloat = 0
    }

    private(set) var snapshot: Snapshot?
    private(set) var pointer: CGPoint?
    @ObservationIgnored private var release: Task<Void, Never>?

    var isFrozen: Bool { snapshot != nil }

    func pointerClosed(at index: Int, count: Int, layout: Snapshot, pointer: CGPoint) {
        guard index >= 0, index < count, layout.columns > 0 else { return }
        release?.cancel()
        release = nil
        if snapshot == nil { snapshot = layout }
        self.pointer = pointer
    }

    func pointerMoved(to point: CGPoint?) {
        guard isFrozen else { return }
        if let point {
            release?.cancel()
            release = nil
            pointer = point
            return
        }
        guard release == nil else { return }
        release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(OrbitMetrics.sidebarAutoHideDelay))
            guard !Task.isCancelled else { return }
            self?.reset()
        }
    }

    func reset() {
        release?.cancel()
        release = nil
        snapshot = nil
        pointer = nil
    }
}
