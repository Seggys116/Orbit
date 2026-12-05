import SwiftUI
import UIKit

// how the window sits across the iphone duo's fold: what the hinge reports and where the fold divides this window.
struct DuoPosture: Equatable {
    enum Hinge: Equatable {
        case unknown
        case closed
        case partiallyOpen
        case fullyOpen
    }

    enum Pose: Equatable {
        // one undivided surface: the outer screen, the inner screen lying flat, or a window on one side of the fold.
        case flat
        // partly folded with the panes side by side.
        case book
        // partly folded with one pane standing over the other.
        case tabletop
        // open flat while the system still asks for content to keep off the fold.
        case spread
    }

    var hinge: Hinge = .unknown
    // rounded to five degrees so a moving hinge does not redraw the app on every sample.
    var angleDegrees: Int?
    // the fold's reserved band in window points, only while the system marks it active.
    var division: CGRect?
    var windowSize: CGSize = .zero

    static let minimumPane: CGFloat = 220
    static let minimumGutter: CGFloat = 16

    // the fold as something to lay out around, or nil when this window should be treated as one surface.
    var fold: DuoFold? {
        guard let division, windowSize.width > 0, windowSize.height > 0 else { return nil }
        let sideBySide = division.height >= division.width
        let length = sideBySide ? windowSize.width : windowSize.height
        let middle = sideBySide ? division.midX : division.midY
        let thickness = max(sideBySide ? division.width : division.height, Self.minimumGutter)
        let lower = middle - thickness / 2
        let upper = middle + thickness / 2
        guard lower >= Self.minimumPane, length - upper >= Self.minimumPane else { return nil }
        return DuoFold(axis: sideBySide ? .sideBySide : .stacked, gap: lower...upper, isPropped: hinge == .partiallyOpen)
    }

    // what a window at `frame` (points in this full-screen posture) would see: the part of the fold inside it.
    func cropped(to frame: CGRect) -> DuoPosture {
        var posture = self
        posture.windowSize = frame.size
        posture.division = division.flatMap { band in
            let inside = band.intersection(frame)
            return inside.isNull || inside.width <= 0 || inside.height <= 0 ? nil : inside.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        return posture
    }

    var pose: Pose {
        guard let fold else { return .flat }
        switch fold.axis {
        case .stacked: return .tabletop
        case .sideBySide: return fold.isPropped ? .book : .spread
        }
    }
}

struct DuoFold: Equatable {
    enum Axis: Equatable {
        case sideBySide
        case stacked
    }

    var axis: Axis
    // the band no content may enter, along x for side by side panes and along y for stacked ones, in window points.
    var gap: ClosedRange<CGFloat>
    var isPropped: Bool
}

private struct DuoPostureKey: EnvironmentKey {
    static let defaultValue = DuoPosture()
}

extension EnvironmentValues {
    var duoPosture: DuoPosture {
        get { self[DuoPostureKey.self] }
        set { self[DuoPostureKey.self] = newValue }
    }
}

// watches the hinge for a view; the probe in VerticalBarEdge.swift owns one and folds its readings into the posture.
final class DuoHingeObserver {
    private(set) var hinge: DuoPosture.Hinge = .unknown
    private(set) var angleDegrees: Int?
    private var isInstalled = false

    func install(on view: UIView, onChange: @escaping () -> Void) {
        guard !isInstalled else { return }
        if #available(iOS 27.1, *) {
            isInstalled = true
            let interaction = UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                let previous = (self.hinge, self.angleDegrees)
                if let hinge = update.hinge {
                    switch hinge.status {
                    case .closed: self.hinge = .closed
                    case .partiallyOpen: self.hinge = .partiallyOpen
                    case .fullyOpen: self.hinge = .fullyOpen
                    default: self.hinge = .unknown
                    }
                    let degrees = Double(hinge.angle) * 180 / .pi
                    self.angleDegrees = Int((degrees / 5).rounded()) * 5
                } else {
                    self.hinge = .unknown
                    self.angleDegrees = nil
                }
                if previous != (self.hinge, self.angleDegrees) { onChange() }
            }
            view.addInteraction(interaction)
        }
    }

    func posture(in window: UIWindow?) -> DuoPosture {
        var posture = DuoPosture(hinge: hinge, angleDegrees: angleDegrees)
        guard let window else { return posture }
        posture.windowSize = window.bounds.size
        if #available(iOS 27.1, *) {
            posture.division = window.reservedRegions(kind: .division)
                .filter(\.isActive)
                .map(\.frame)
                .max { $0.width * $0.height < $1.width * $1.height }
        }
        return posture
    }
}
