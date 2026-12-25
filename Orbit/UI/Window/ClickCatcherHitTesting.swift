//  hitTest(_:) receives its point in the superview's coordinate space, not the receiver's own.
//  Conform to OrbitClickCatching (a declared marker, not a name-suffix check) to be found by click recovery.

import AppKit

protocol OrbitClickCatching: NSView {}

/// Drawn over other views: where it shields a point, nothing behind it is under the pointer.
protocol OrbitClickShielding: NSView {
    func shields(_ pointInWindow: NSPoint) -> Bool
}

extension NSView {
    func orbitFrontmostShield(at pointInWindow: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        for subview in subviews.reversed() {
            if let shield = subview.orbitFrontmostShield(at: pointInWindow) { return shield }
        }
        return (self as? OrbitClickShielding)?.shields(pointInWindow) == true ? self : nil
    }

    func orbitIsInFront(of other: NSView) -> Bool {
        func path(to view: NSView) -> [NSView] {
            Array(sequence(first: view, next: \.superview)).reversed()
        }
        let mine = path(to: self), theirs = path(to: other)
        let shared = zip(mine, theirs).prefix { $0 === $1 }.count
        guard shared > 0 else { return false }
        guard shared < mine.count, shared < theirs.count else { return mine.count > theirs.count }
        let siblings = mine[shared - 1].subviews
        guard let front = siblings.firstIndex(where: { $0 === mine[shared] }),
              let back = siblings.firstIndex(where: { $0 === theirs[shared] }) else { return false }
        return front > back
    }

    func orbitContainsHitTestPoint(_ point: NSPoint) -> Bool {
        guard let superview else { return bounds.contains(point) }
        return bounds.contains(convert(point, from: superview))
    }
}
