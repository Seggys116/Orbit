import AVFoundation

// renders text with the installed system voices into pcm clips, so it plays through the same player as every engine.
final class SystemSpeechEngine: SpeechEngine {

    nonisolated var kind: SpeechEngineKind { .system }

    func readiness(for language: String?) async -> SpeechEngineReadiness { .ready }

    func prepare(for language: String?) async throws {}

    func unload() async {}

    func synthesize(_ text: String, language: String?, speed: Double) async throws -> SpeechClip {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return SpeechClip(samples: [], sampleRate: 22_050) }

        let utterance = AVSpeechUtterance(string: spoken)
        utterance.voice = Self.voice(for: language, preferred: ReaderSettings.speechVoiceIdentifier)
        utterance.rate = Self.utteranceRate(forSpeed: speed)

        let collector = ClipCollector()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(utterance, continuation: continuation)
            }
        } onCancel: {
            collector.fail(CancellationError())
        }
    }

    // MARK: - rate

    /// 1.0 speed is the system default rate; slower and faster speeds are spread either side of it.
    nonisolated static func utteranceRate(forSpeed speed: Double) -> Float {
        let normal = Double(AVSpeechUtteranceDefaultSpeechRate)
        let slowest = normal * 0.76
        let fastest = normal * 1.3
        let clamped = min(max(speed, 0.5), 2.0)
        let rate: Double
        if clamped <= 1 {
            rate = slowest + (clamped - 0.5) / 0.5 * (normal - slowest)
        } else {
            rate = normal + (clamped - 1) * (fastest - normal)
        }
        return Float(min(max(rate, Double(AVSpeechUtteranceMinimumSpeechRate)), Double(AVSpeechUtteranceMaximumSpeechRate)))
    }

    // MARK: - voices

    /// the chosen voice when it speaks the page's language, otherwise the best installed voice for it.
    static func voice(for language: String?, preferred: String?) -> AVSpeechSynthesisVoice? {
        let tag = (language?.isEmpty == false ? language : nil) ?? AVSpeechSynthesisVoice.currentLanguageCode()
        let primary = primarySubtag(tag)

        if let preferred, let voice = AVSpeechSynthesisVoice(identifier: preferred),
           language == nil || primarySubtag(voice.language) == primary {
            return voice
        }
        return bestVoice(for: tag, among: AVSpeechSynthesisVoice.speechVoices()) ?? AVSpeechSynthesisVoice(language: tag)
    }

    /// best installed voice for the language: exact language and region first, then premium, enhanced, default.
    /// novelty and eloquence voices are skipped, and personal voices only count once already authorized.
    nonisolated static func bestVoice(for language: String?, among voices: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        let tag = normalizedTag((language?.isEmpty == false ? language : nil) ?? AVSpeechSynthesisVoice.currentLanguageCode())
        let primary = primarySubtag(tag)
        let candidates = usableVoices(voices).filter { primarySubtag($0.language) == primary }
        return candidates.max { lhs, rhs in
            let left = (normalizedTag(lhs.language) == tag ? 1 : 0, lhs.quality.rawValue)
            let right = (normalizedTag(rhs.language) == tag ? 1 : 0, rhs.quality.rawValue)
            if left != right { return left < right }
            return lhs.identifier > rhs.identifier
        }
    }

    /// every usable voice for a picker, the page language first, then by quality and name.
    nonisolated static func availableVoices(for language: String?) -> [ReadAloudVoiceOption] {
        let tag = normalizedTag((language?.isEmpty == false ? language : nil) ?? AVSpeechSynthesisVoice.currentLanguageCode())
        let primary = primarySubtag(tag)
        let voices = usableVoices(AVSpeechSynthesisVoice.speechVoices())
        let options = voices.map { voice -> (option: ReadAloudVoiceOption, matches: Bool, quality: Int) in
            let label: String
            switch voice.quality {
            case .premium: label = "Premium"
            case .enhanced: label = "Enhanced"
            default: label = "Standard"
            }
            return (
                ReadAloudVoiceOption(id: voice.identifier, name: voice.name, language: voice.language, qualityLabel: label),
                primarySubtag(voice.language) == primary,
                voice.quality.rawValue
            )
        }
        return options.sorted { lhs, rhs in
            if lhs.matches != rhs.matches { return lhs.matches }
            if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
            let order = lhs.option.name.localizedCaseInsensitiveCompare(rhs.option.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.option.id < rhs.option.id
        }.map(\.option)
    }

    /// true when an enhanced or premium voice for the language is installed.
    nonisolated static func hasHighQualityVoice(for language: String?) -> Bool {
        let primary = primarySubtag(normalizedTag((language?.isEmpty == false ? language : nil) ?? AVSpeechSynthesisVoice.currentLanguageCode()))
        return usableVoices(AVSpeechSynthesisVoice.speechVoices()).contains {
            primarySubtag($0.language) == primary && $0.quality.rawValue >= AVSpeechSynthesisVoiceQuality.enhanced.rawValue
        }
    }

    private nonisolated static func usableVoices(_ voices: [AVSpeechSynthesisVoice]) -> [AVSpeechSynthesisVoice] {
        let personalAllowed = AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized
        return voices.filter { voice in
            if voice.voiceTraits.contains(.isNoveltyVoice) { return false }
            if voice.identifier.lowercased().contains("eloquence") { return false }
            if voice.voiceTraits.contains(.isPersonalVoice) { return personalAllowed }
            return true
        }
    }

    private nonisolated static func normalizedTag(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private nonisolated static func primarySubtag(_ tag: String) -> String {
        let normalized = normalizedTag(tag)
        return normalized.split(separator: "-").first.map(String.init) ?? normalized
    }
}

// gathers the buffers the synthesizer writes; they arrive on its own queue, so state is behind a lock.
nonisolated private final class ClipCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate: Double = 0
    private var continuation: CheckedContinuation<SpeechClip, Error>?
    private var synthesizer: AVSpeechSynthesizer?
    private var finished = false

    func start(_ utterance: AVSpeechUtterance, continuation: CheckedContinuation<SpeechClip, Error>) {
        let synthesizer = AVSpeechSynthesizer()
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.synthesizer = synthesizer
        lock.unlock()
        synthesizer.write(utterance) { [self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                finish()
            } else {
                append(pcm)
            }
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        let mono = Self.monoSamples(buffer)
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if sampleRate == 0 { sampleRate = buffer.format.sampleRate }
        samples.append(contentsOf: mono)
    }

    func finish() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let clip = SpeechClip(samples: samples, sampleRate: sampleRate > 0 ? sampleRate : 22_050)
        synthesizer = nil
        lock.unlock()
        continuation?.resume(returning: clip)
    }

    func fail(_ error: Error) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let stopping = synthesizer
        synthesizer = nil
        lock.unlock()
        stopping?.stopSpeaking(at: .immediate)
        continuation?.resume(throwing: error)
    }

    private static func monoSamples(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        let channels = max(Int(buffer.format.channelCount), 1)
        let interleaved = buffer.format.isInterleaved
        var out = [Float](repeating: 0, count: frames)

        func mix(_ read: (Int, Int) -> Float) {
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += read(channel, frame) }
                out[frame] = sum / Float(channels)
            }
        }

        if let data = buffer.floatChannelData {
            mix { channel, frame in interleaved ? data[0][frame * channels + channel] : data[channel][frame] }
        } else if let data = buffer.int16ChannelData {
            mix { channel, frame in
                Float(interleaved ? data[0][frame * channels + channel] : data[channel][frame]) / 32_768
            }
        } else if let data = buffer.int32ChannelData {
            mix { channel, frame in
                Float(interleaved ? data[0][frame * channels + channel] : data[channel][frame]) / 2_147_483_648
            }
        }
        return out
    }
}
