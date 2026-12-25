import CoreGraphics
import Observation

enum TopTabSwitcherPhase: Equatable, Sendable {
    case hidden
    case resting
    case expanded
}

enum TopTabHold: Hashable, Sendable {
    case menu, popover, rename, drag, keyboard
}

/// one per window. every rect is in OrbitWindowCoordinateSpace, origin top left.
@MainActor
@Observable
final class TopTabSwitcherState {
    var phase: TopTabSwitcherPhase = .hidden
    var holds: Set<TopTabHold> = []
    var keyboardFocusRequest = 0
    @ObservationIgnored let itemSignals = TopTabItemSignals()

    /// the tab count in the toolbar, which the index hangs from. null while no toolbar has one
    var countFrame: CGRect = .null
    var slideTarget: AnyHashable?
    var indexBottom: CGFloat = 0
    var isFullScreen = false

    @ObservationIgnored var coveredFrame: CGRect = .null
    /// keys typed since the Command Bar was opened from here, until its field has the keyboard
    @ObservationIgnored var typeahead: CommandBarTypeahead?
    @ObservationIgnored var takeKeyboard: (() -> Void)?
    @ObservationIgnored private var items: [AnyHashable: [ObjectIdentifier?: () -> CGRect?]] = [:]

    var itemFrames: [AnyHashable: CGRect] {
        items.compactMapValues { sources in sources.values.lazy.compactMap { $0() }.first }
    }

    func setItem(_ id: AnyHashable, owner: ObjectIdentifier? = nil, frame: (() -> CGRect?)?) {
        if let frame {
            items[id, default: [:]][owner] = frame
        } else {
            items[id]?[owner] = nil
            if items[id]?.isEmpty == true { items[id] = nil }
        }
    }

    func frame(ofItem id: AnyHashable) -> CGRect? {
        items[id]?.values.lazy.compactMap { $0() }.first
    }

    func items(at point: CGPoint) -> [AnyHashable] {
        itemFrames.filter { $0.value.contains(point) }
            .sorted { $0.value.width * $0.value.height < $1.value.width * $1.value.height }
            .map(\.key)
    }

    func hasItem(at point: CGPoint) -> Bool {
        items.values.contains { sources in sources.values.contains { $0()?.contains(point) == true } }
    }
}
