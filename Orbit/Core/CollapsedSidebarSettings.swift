import Foundation
import Observation

enum CollapsedSidebarStyle: String, CaseIterable, Identifiable, Sendable {
    case sidebarOverlay
    case oneRow
    case tabIndex

    var id: String { rawValue }

    var usesTopTabs: Bool { self != .sidebarOverlay }
}

@MainActor
@Observable
final class CollapsedSidebarSettings {
    #if DEBUG
    static var shared = CollapsedSidebarSettings()
    #else
    static let shared = CollapsedSidebarSettings()
    #endif

    static let defaultsKey = "OrbitCollapsedSidebarStyle"

    @ObservationIgnored private let defaults: UserDefaults

    var style: CollapsedSidebarStyle {
        didSet {
            guard style != oldValue else { return }
            defaults.set(style.rawValue, forKey: Self.defaultsKey)
        }
    }

    init(defaults: UserDefaults = OrbitDefaults.standard) {
        self.defaults = defaults
        style = defaults.string(forKey: Self.defaultsKey).flatMap(CollapsedSidebarStyle.init) ?? .sidebarOverlay
    }
}
