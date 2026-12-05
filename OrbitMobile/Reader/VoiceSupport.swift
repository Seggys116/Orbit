import Network
import Observation
import UIKit

// whether the current connection is metered, so a large voice download can ask first.
@MainActor
@Observable
final class NetworkCost {
    static let shared = NetworkCost()

    private(set) var isExpensive = false
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive
            Task { @MainActor in self?.isExpensive = expensive }
        }
        monitor.start(queue: DispatchQueue(label: "com.orbit.browser.network-cost"))
    }
}

@MainActor
enum VoiceDownloads {
    static let cellularThreshold: Int64 = 100_000_000

    static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func needsCellularWarning(_ model: KokoroModel) -> Bool {
        (model.expectedBytes ?? 0) > cellularThreshold && NetworkCost.shared.isExpensive
    }

    static var deviceName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }
}

nonisolated extension KokoroLanguage {
    // the bcp-47 prefix the voice setting is keyed by.
    var languageCode: String {
        switch self {
        case .english: return "en"
        case .spanish: return "es"
        case .french: return "fr"
        case .japanese: return "ja"
        case .mandarin: return "zh"
        }
    }
}

enum KokoroVoiceName {
    // "af_heart" reads "Heart (US, female)": the first letter of the id is the accent, the second the gender.
    static func display(_ id: String) -> String {
        let parts = id.split(separator: "_", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].count == 2 else { return id }
        let prefix = Array(parts[0])
        let accents: [Character: String] = ["a": "US", "b": "UK", "e": "Spanish", "f": "French", "j": "Japanese", "z": "Mandarin"]
        let genders: [Character: String] = ["f": "female", "m": "male"]
        let details = [accents[prefix[0]], genders[prefix[1]]].compactMap { $0 }
        let name = parts[1].prefix(1).uppercased() + parts[1].dropFirst()
        return details.isEmpty ? name : "\(name) (\(details.joined(separator: ", ")))"
    }
}

// where the app opens its settings when a message points the person to them.
enum SettingsRoute: Hashable {
    case voices
}
