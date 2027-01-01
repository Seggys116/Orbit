import Foundation
import Observation

@MainActor
@Observable
final class PageFitSettings {
    static let shared = PageFitSettings()

    private enum Key {
        static let enabled = "PageFit.enabled"
        static let appleIntelligence = "PageFit.appleIntelligence"
        static let originalHosts = "PageFit.originalHosts"
    }

    var isEnabled: Bool {
        didSet {
            OrbitDefaults.standard.set(isEnabled, forKey: Key.enabled)
            CameraWrapCoordinator.shared.settingsDidChange()
        }
    }

    var usesAppleIntelligence: Bool {
        didSet {
            OrbitDefaults.standard.set(usesAppleIntelligence, forKey: Key.appleIntelligence)
            CameraWrapCoordinator.shared.settingsDidChange()
        }
    }

    private(set) var originalHosts: Set<String> {
        didSet { OrbitDefaults.standard.set(originalHosts.sorted(), forKey: Key.originalHosts) }
    }

    private init() {
        let defaults = OrbitDefaults.standard
        isEnabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        usesAppleIntelligence = defaults.object(forKey: Key.appleIntelligence) as? Bool ?? true
        originalHosts = Set((defaults.stringArray(forKey: Key.originalHosts) ?? []).map { $0.lowercased() })
    }

    var sortedOriginalHosts: [String] { originalHosts.sorted() }

    func showsOriginal(host: String) -> Bool {
        originalHosts.contains(host.lowercased())
    }

    func setShowsOriginal(_ showsOriginal: Bool, host: String) {
        let host = host.lowercased()
        guard showsOriginal != originalHosts.contains(host) else { return }
        if showsOriginal {
            originalHosts.insert(host)
        } else {
            originalHosts.remove(host)
        }
        CameraWrapCoordinator.shared.settingsDidChange()
        PageFitCoordinator.shared.originalChoiceDidChange(host: host)
    }
}
