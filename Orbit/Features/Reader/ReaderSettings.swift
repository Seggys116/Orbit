import Foundation

// key names are load-bearing: renaming one resets the preference.
@MainActor
enum ReaderSettings {

    #if DEBUG
    static var defaults: UserDefaults = OrbitDefaults.standard
    #else
    static let defaults: UserDefaults = OrbitDefaults.standard
    #endif

    static let appearanceKey = "OrbitReaderAppearance.v1"
    static let smartTemplatesKey = "OrbitReaderSmartTemplates"
    static let describeImagesKey = "OrbitReaderDescribeImages"
    static let filterNoiseKey = "OrbitReaderFilterNoise"
    static let openWithVoiceOverKey = "OrbitReaderOpensWithVoiceOver"
    static let speechRateKey = "OrbitReadAloudRate"
    static let speechVoiceKey = "OrbitReadAloudVoice"
    static let darkModeIntelligenceKey = "OrbitSiteDarkModeIntelligence"

    static let minimumSpeechRate = 0.5
    static let maximumSpeechRate = 2.0

    static var appearance: ReaderAppearance {
        get {
            guard let data = defaults.data(forKey: appearanceKey),
                  let value = try? JSONDecoder().decode(ReaderAppearance.self, from: data) else { return .standard }
            return value
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: appearanceKey)
        }
    }

    /// turn a page into a recipe, guide, review and similar views with apple intelligence or page data.
    static var usesSmartTemplates: Bool {
        get { flag(smartTemplatesKey, default: true) }
        set { defaults.set(newValue, forKey: smartTemplatesKey) }
    }

    /// describe images the page left without alt text, on device only.
    static var describesImages: Bool {
        get { flag(describeImagesKey, default: true) }
        set { defaults.set(newValue, forKey: describeImagesKey) }
    }

    /// drop newsletter prompts, share bars, affiliate filler and similar from the reader.
    static var filtersNoise: Bool {
        get { flag(filterNoiseKey, default: true) }
        set { defaults.set(newValue, forKey: filterNoiseKey) }
    }

    /// open articles in the reader when voiceover is running.
    static var opensWithVoiceOver: Bool {
        get { flag(openWithVoiceOverKey, default: false) }
        set { defaults.set(newValue, forKey: openWithVoiceOverKey) }
    }

    /// 1.0 is normal speed.
    static var speechRate: Double {
        get {
            let stored = defaults.object(forKey: speechRateKey) as? Double ?? 1.0
            return min(max(stored, minimumSpeechRate), maximumSpeechRate)
        }
        set { defaults.set(min(max(newValue, minimumSpeechRate), maximumSpeechRate), forKey: speechRateKey) }
    }

    /// an AVSpeechSynthesisVoice identifier; nil follows the page language.
    static var speechVoiceIdentifier: String? {
        get { defaults.string(forKey: speechVoiceKey) }
        set { defaults.set(newValue, forKey: speechVoiceKey) }
    }

    /// let apple intelligence correct logos, brand colours and diagrams once per site when dark mode is on.
    static var refinesDarkModeWithIntelligence: Bool {
        get { flag(darkModeIntelligenceKey, default: true) }
        set { defaults.set(newValue, forKey: darkModeIntelligenceKey) }
    }

    private static func flag(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }
}
