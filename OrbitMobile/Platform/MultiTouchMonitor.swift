import UIKit

// counts the fingers on a window without ever recognizing anything, so a swiftui drag, which only sees its own
// touch, can tell that it is one finger of a pinch.
final class MultiTouchMonitor: UIGestureRecognizer, UIGestureRecognizerDelegate {
    // every window has its own monitor; fingers in two windows are not a pinch.
    private static let monitors = NSHashTable<MultiTouchMonitor>.weakObjects()

    static var isMultiTouch: Bool { monitors.allObjects.contains { $0.touchesDown.count > 1 } }

    private var touchesDown: Set<ObjectIdentifier> = []

    var onTouch: (() -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        Self.monitors.add(self)
    }

    override func reset() {
        super.reset()
        touchesDown.removeAll()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { touchesDown.insert(ObjectIdentifier(touch)) }
        onTouch?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches, with: event)
    }

    private func lift(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { touchesDown.remove(ObjectIdentifier(touch)) }
        let remaining = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled && !touches.contains($0) } ?? []
        // failing once the last finger lifts resets it for the next touch sequence.
        if remaining.isEmpty {
            touchesDown.removeAll()
            state = .failed
        }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
