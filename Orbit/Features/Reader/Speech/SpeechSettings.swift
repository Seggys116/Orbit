import Foundation

/// which on-device build of the english model to run: compact is smaller, standard uses the gpu for the last stages.
nonisolated enum KokoroModelChoice: String, Codable, CaseIterable, Sendable {
    case compact
    case standard

    var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        }
    }
}

// key names are load-bearing: renaming one resets the preference.
// the read-aloud rate stays in ReaderSettings.speechRate.
@MainActor
enum SpeechSettings {

    #if DEBUG
    static var defaults: UserDefaults = OrbitDefaults.standard
    #else
    static let defaults: UserDefaults = OrbitDefaults.standard
    #endif

    static let engineKey = "OrbitSpeechEngine"
    static let kokoroModelKey = "OrbitSpeechKokoroModel"
    static let kokoroVoiceKeyPrefix = "OrbitSpeechKokoroVoice."
    static let openAIVoiceKey = "OrbitSpeechOpenAIVoice"
    static let openAIModelKey = "OrbitSpeechOpenAIModel"

    /// posted on the main actor after any voice setting changes.
    nonisolated static let didChangeNotification = Notification.Name("OrbitSpeechSettingsDidChange")

    static let defaultOpenAIVoice = "marin"
    static let defaultOpenAIModel = "gpt-realtime-2.1-mini"

    static var engine: SpeechEngineKind {
        get { defaults.string(forKey: engineKey).flatMap(SpeechEngineKind.init(rawValue:)) ?? .kokoro }
        set { defaults.set(newValue.rawValue, forKey: engineKey); changed() }
    }

    static var kokoroModel: KokoroModelChoice {
        get { defaults.string(forKey: kokoroModelKey).flatMap(KokoroModelChoice.init(rawValue:)) ?? .compact }
        set { defaults.set(newValue.rawValue, forKey: kokoroModelKey); changed() }
    }

    /// the voice for the language family of `language` (bcp-47, nil reads as english).
    static func kokoroVoice(for language: String?) -> String {
        let family = KokoroLanguage(bcp47: language) ?? .english
        let voices = family.voices
        if let stored = defaults.string(forKey: kokoroVoiceKeyPrefix + family.rawValue), voices.contains(stored) {
            return stored
        }
        if family == .english, KokoroLanguage.isBritishEnglish(language), voices.contains("bf_emma") {
            return "bf_emma"
        }
        return family.defaultVoice
    }

    static func setKokoroVoice(_ voice: String, for language: String?) {
        let family = KokoroLanguage(bcp47: language) ?? .english
        defaults.set(voice, forKey: kokoroVoiceKeyPrefix + family.rawValue)
        changed()
    }

    static var openAIVoice: String {
        get { defaults.string(forKey: openAIVoiceKey) ?? defaultOpenAIVoice }
        set { defaults.set(newValue, forKey: openAIVoiceKey); changed() }
    }

    static var openAIModel: String {
        get { defaults.string(forKey: openAIModelKey) ?? defaultOpenAIModel }
        set { defaults.set(newValue, forKey: openAIModelKey); changed() }
    }

    private static func changed() {
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}
