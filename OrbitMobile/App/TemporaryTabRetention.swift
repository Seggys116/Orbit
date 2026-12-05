import Foundation

// how long a tab in the temporary space lasts once it stops being used. until quit is the mac's behaviour; the
// windows keep tabs across a quit and close each one when it has gone unused that long. a per-device choice, it
// never syncs.
enum TemporaryTabRetention: String, CaseIterable, Identifiable {
    case untilQuit
    case hour
    case day
    case week

    static let key = "OrbitTemporaryTabRetention"

    var id: String { rawValue }

    static var current: TemporaryTabRetention {
        OrbitDefaults.standard.string(forKey: key).flatMap(TemporaryTabRetention.init(rawValue:)) ?? .untilQuit
    }

    var title: String {
        switch self {
        case .untilQuit: "Until Orbit Quits"
        case .hour: "1 Hour"
        case .day: "1 Day"
        case .week: "1 Week"
        }
    }

    // nil keeps nothing across a quit.
    var interval: TimeInterval? {
        switch self {
        case .untilQuit: nil
        case .hour: 60 * 60
        case .day: 24 * 60 * 60
        case .week: 7 * 24 * 60 * 60
        }
    }

    // how the space describes itself, in its header and in settings.
    var explanation: String {
        switch self {
        case .untilQuit: "Tabs here close when you quit Orbit and don't sync"
        case .hour: "Tabs here close after an hour unused and don't sync"
        case .day: "Tabs here close after a day unused and don't sync"
        case .week: "Tabs here close after a week unused and don't sync"
        }
    }
}
