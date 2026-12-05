import Foundation
import Observation

// how the browser lays out on a screen with a vertical bar column (the iphone duo's outer screen).
enum OuterScreenLayout: String, CaseIterable, Identifiable {
    case likeIPhone
    case sideRail

    var id: String { rawValue }

    var title: String {
        switch self {
        case .likeIPhone: "Like iPhone"
        case .sideRail: "Side Rail"
        }
    }
}

@MainActor
@Observable
final class OuterScreenSettings {
    static let shared = OuterScreenSettings()

    private enum Key {
        static let layout = "OuterScreen.layout"
    }

    var layout: OuterScreenLayout {
        didSet { OrbitDefaults.standard.set(layout.rawValue, forKey: Key.layout) }
    }

    private init() {
        layout = OrbitDefaults.standard.string(forKey: Key.layout).flatMap(OuterScreenLayout.init(rawValue:)) ?? .likeIPhone
    }
}
