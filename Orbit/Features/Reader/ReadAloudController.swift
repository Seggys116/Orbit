import AVFoundation
import MediaPlayer
import Observation

// reads reader segments aloud one at a time through the speech engine the person picked, rendering a few
// segments ahead and playing the clips through one audio engine so the page can follow along.
@MainActor
@Observable
final class ReadAloudController {

    private(set) var isPlaying = false
    private(set) var isPaused = false
    /// the data-speak-index being read, nil when stopped.
    private(set) var currentIndex: Int?
    /// 0...1 across all segments.
    private(set) var progress: Double = 0
    private(set) var phase: ReadAloudPhase = .idle
    var title: String = ""

    /// called with the index to highlight, or nil to clear the highlight.
    @ObservationIgnored var onHighlight: ((Int?) -> Void)?

    private(set) var segments: [ReadAloudSegment] = []

    @ObservationIgnored private var language: String?
    @ObservationIgnored private var position = 0
    @ObservationIgnored private var isSessionActive = false

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private let playerNode = AVAudioPlayerNode()
    @ObservationIgnored private var pipelineRate: Double?

    // every restart bumps the token, so completions and renders from an older run are ignored
    @ObservationIgnored private var runToken = 0
    @ObservationIgnored private var pumpTask: Task<Void, Never>?
    @ObservationIgnored private var renderQueue: RenderQueue?
    @ObservationIgnored private var slotWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var scheduled: [Int] = []
    @ObservationIgnored private var startedPosition: Int?
    @ObservationIgnored private var pumpFinished = false
    @ObservationIgnored private var activeSpeed = 1.0
    @ObservationIgnored private var activeEngineKind: SpeechEngineKind?
    @ObservationIgnored private var settingsAreStale = false

    @ObservationIgnored private var commandTargets: [(command: MPRemoteCommand, token: Any)] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    #if os(iOS)
    nonisolated static let audioSessionDidChange = Notification.Name("OrbitAudioSessionDidChange")
    nonisolated static let audioSessionIsActiveKey = "isActive"
    #endif

    init() {
        audioEngine.attach(playerNode)
    }

    isolated deinit {
        stop()
    }

    // MARK: - control

    func load(segments: [ReadAloudSegment], language: String?, title: String = "") {
        stop()
        self.segments = segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.language = language
        self.title = title
        position = 0
    }

    func play() {
        guard !segments.isEmpty else { return }
        if isPaused {
            resume()
        } else if !isPlaying {
            beginSession()
            speak(at: min(position, segments.count - 1))
        }
    }

    func play(from index: Int) {
        guard let target = segments.firstIndex(where: { $0.index == index }) else { return }
        beginSession()
        speak(at: target)
    }

    func pause() {
        guard isPlaying else { return }
        playerNode.pause()
        isPlaying = false
        isPaused = true
        phase = .paused
        updateNowPlaying()
    }

    func resume() {
        guard isPaused else { return }
        if settingsAreStale {
            speak(at: startedPosition ?? position)
            return
        }
        isPaused = false
        isPlaying = true
        if pipelineRate != nil {
            do {
                try ensureEngineRunning()
                playerNode.play()
            } catch {
                fail(Self.message(for: error))
                return
            }
        }
        if startedPosition != nil {
            phase = .playing
        } else if !scheduled.isEmpty {
            markStartedIfPossible()
        } else {
            phase = .preparing(message: "Loading voice…", fraction: nil)
        }
        updateNowPlaying()
    }

    func stop() {
        halt()
        phase = .idle
    }

    func skipForward() {
        guard isSessionActive else { return }
        let next = (startedPosition ?? position) + 1
        if next < segments.count {
            speak(at: next)
        } else {
            stop()
        }
    }

    func skipBackward() {
        guard isSessionActive else { return }
        speak(at: max((startedPosition ?? position) - 1, 0))
    }

    // MARK: - pipeline

    private func speak(at target: Int) {
        guard segments.indices.contains(target) else {
            stop()
            return
        }
        resetPlayback()
        resetPipeline()
        position = target
        isPlaying = true
        isPaused = false
        settingsAreStale = false
        phase = .preparing(message: "Loading voice…", fraction: nil)

        activeSpeed = ReaderSettings.speechRate
        let engine = SpeechEngineRegistry.shared.current
        activeEngineKind = engine.kind
        let token = runToken
        pumpTask = Task { [weak self] in
            await self?.pump(engine: engine, from: target, token: token)
        }
        updateNowPlaying()
    }

    private func pump(engine: any SpeechEngine, from start: Int, token: Int) async {
        let language = self.language
        let speed = activeSpeed
        do {
            var readiness = await engine.readiness(for: language)
            while case .downloading(_, let fraction) = readiness {
                guard token == runToken else { return }
                phase = .preparing(message: Self.downloadMessage(fraction), fraction: fraction)
                try await Task.sleep(for: .milliseconds(500))
                readiness = await engine.readiness(for: language)
            }
            guard token == runToken else { return }
            guard readiness == .ready else {
                fail(Self.message(for: readiness))
                return
            }
            try await engine.prepare(for: language)
            guard token == runToken else { return }
            if !isPaused { phase = .preparing(message: "Loading voice…", fraction: nil) }

            let queue = RenderQueue()
            renderQueue = queue
            func prefetch(_ index: Int) {
                guard segments.indices.contains(index), queue.tasks[index] == nil else { return }
                let text = segments[index].text
                queue.tasks[index] = Task { try await engine.synthesize(text, language: language, speed: speed) }
            }

            var next = start
            while next < segments.count {
                for ahead in next...min(next + 2, segments.count - 1) { prefetch(ahead) }
                guard let task = queue.tasks[next] else { return }
                let clip = try await task.value
                guard token == runToken else { return }
                queue.tasks[next] = nil
                while scheduled.count >= 2 {
                    await waitForSlot()
                    guard token == runToken else { return }
                }
                try schedule(clip, position: next, token: token)
                next += 1
            }
            pumpFinished = true
            if scheduled.isEmpty, startedPosition == nil { stop() }
        } catch {
            guard token == runToken, !(error is CancellationError) else { return }
            fail(Self.message(for: error))
        }
    }

    private func waitForSlot() async {
        await withCheckedContinuation { slotWaiter = $0 }
    }

    private func wakeSlotWaiter() {
        let waiter = slotWaiter
        slotWaiter = nil
        waiter?.resume()
    }

    private func schedule(_ clip: SpeechClip, position target: Int, token: Int) throws {
        guard clip.sampleRate > 0, !clip.samples.isEmpty else { return }
        let rate = pipelineRate ?? clip.sampleRate
        if pipelineRate == nil {
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return }
            audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
            pipelineRate = rate
        }
        try ensureEngineRunning()

        var samples = Self.resample(clip.samples, from: clip.sampleRate, to: rate)
        if segments[target].isHeading {
            samples.append(contentsOf: [Float](repeating: 0, count: Int(0.25 * rate)))
        }
        guard let buffer = Self.makeBuffer(samples, sampleRate: rate) else { return }

        scheduled.append(target)
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.bufferFinished(token: token, position: target) }
        }
        if !isPaused, !playerNode.isPlaying { playerNode.play() }
        markStartedIfPossible()
    }

    private func ensureEngineRunning() throws {
        guard !audioEngine.isRunning else { return }
        audioEngine.prepare()
        try audioEngine.start()
    }

    // the highlight moves when a buffer actually starts, which is when the one before it finishes
    private func markStartedIfPossible() {
        guard !isPaused, startedPosition == nil, let next = scheduled.first else { return }
        startedPosition = next
        position = next
        let segment = segments[next]
        currentIndex = segment.index
        progress = Double(next) / Double(max(segments.count, 1))
        isPlaying = true
        phase = .playing
        onHighlight?(segment.index)
        updateNowPlaying()
    }

    private func bufferFinished(token: Int, position finished: Int) {
        guard token == runToken else { return }
        if scheduled.first == finished { scheduled.removeFirst() }
        startedPosition = nil
        wakeSlotWaiter()
        if !scheduled.isEmpty {
            markStartedIfPossible()
        } else if pumpFinished {
            stop()
        } else if !isPaused {
            phase = .preparing(message: "Loading voice…", fraction: nil)
        }
    }

    private func resetPlayback() {
        runToken += 1
        pumpTask?.cancel()
        pumpTask = nil
        renderQueue?.cancelAll()
        renderQueue = nil
        wakeSlotWaiter()
        scheduled.removeAll()
        startedPosition = nil
        pumpFinished = false
        playerNode.stop()
    }

    private func resetPipeline() {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.disconnectNodeOutput(playerNode)
        pipelineRate = nil
    }

    private func halt() {
        resetPlayback()
        resetPipeline()
        let wasActive = isSessionActive || currentIndex != nil
        isPlaying = false
        isPaused = false
        currentIndex = nil
        progress = 0
        position = 0
        settingsAreStale = false
        if wasActive { onHighlight?(nil) }
        endSession()
    }

    private func fail(_ message: String) {
        halt()
        phase = .failed(message: message)
    }

    private static func makeBuffer(_ samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        return buffer
    }

    private nonisolated static func resample(_ samples: [Float], from source: Double, to target: Double) -> [Float] {
        guard source > 0, target > 0, source != target, samples.count > 1 else { return samples }
        let count = max(Int((Double(samples.count) * target / source).rounded()), 1)
        let ratio = source / target
        let last = samples.count - 1
        var out = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let position = Double(index) * ratio
            let lower = min(Int(position), last)
            let upper = min(lower + 1, last)
            let fraction = Float(position - Double(lower))
            out[index] = samples[lower] + (samples[upper] - samples[lower]) * fraction
        }
        return out
    }

    // MARK: - messages

    private static func downloadMessage(_ fraction: Double?) -> String {
        guard let fraction else { return "Downloading voice…" }
        return "Downloading voice… \(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    private static func message(for readiness: SpeechEngineReadiness) -> String {
        switch readiness {
        case .ready: return ""
        case .needsDownload: return "Download the Kokoro voice in Settings > Voices"
        case .downloading(_, let fraction): return downloadMessage(fraction)
        case .needsKey: return "Add an OpenAI key in Settings > Voices"
        case .unavailable(let reason): return reason
        }
    }

    private static func message(for error: Error) -> String {
        guard let engineError = error as? SpeechEngineError else { return error.localizedDescription }
        switch engineError {
        case .notReady(let readiness): return message(for: readiness)
        case .missingKey: return "Add an OpenAI key in Settings > Voices"
        case .network(let detail): return "Couldn't reach the voice: \(detail)"
        case .unfaithful: return "The OpenAI voice didn't read the text exactly, so reading stopped"
        case .failed(let detail): return detail
        }
    }

    // MARK: - system voice helpers for the settings screens

    nonisolated static func bestVoice(for language: String?, among voices: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        SystemSpeechEngine.bestVoice(for: language, among: voices)
    }

    nonisolated static func availableVoices(for language: String?) -> [ReadAloudVoiceOption] {
        SystemSpeechEngine.availableVoices(for: language)
    }

    nonisolated static func hasHighQualityVoice(for language: String?) -> Bool {
        SystemSpeechEngine.hasHighQualityVoice(for: language)
    }

    // MARK: - audio session, observers, remote commands, now playing

    private func beginSession() {
        guard !isSessionActive else { return }
        isSessionActive = true
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        try? session.setActive(true)
        NotificationCenter.default.post(name: Self.audioSessionDidChange, object: nil, userInfo: [Self.audioSessionIsActiveKey: true])
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                == AVAudioSession.InterruptionType.began.rawValue
            guard began else { return }
            let owner = self
            Task { @MainActor in owner?.pause() }
        })
        #endif
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.engineConfigurationChanged() }
        })
        for name in [UserDefaults.didChangeNotification, SpeechSettings.didChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let owner = self
                Task { @MainActor in owner?.settingsMayHaveChanged() }
            })
        }
        installRemoteCommands()
    }

    private func endSession() {
        guard isSessionActive else { return }
        isSessionActive = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        removeRemoteCommands()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        NotificationCenter.default.post(name: Self.audioSessionDidChange, object: nil, userInfo: [Self.audioSessionIsActiveKey: false])
        #endif
    }

    // a route change stops the audio engine and drops scheduled buffers, so read again from the current segment
    private func engineConfigurationChanged() {
        guard isSessionActive, isPlaying, !audioEngine.isRunning else { return }
        speak(at: startedPosition ?? position)
    }

    // a new speed or engine re-renders from the current segment; while paused it waits for resume
    private func settingsMayHaveChanged() {
        guard isSessionActive, isPlaying || isPaused else { return }
        let changed = abs(ReaderSettings.speechRate - activeSpeed) > 0.001 || SpeechSettings.engine != activeEngineKind
        guard changed else { return }
        if isPaused {
            settingsAreStale = true
        } else {
            speak(at: startedPosition ?? position)
        }
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { [weak self] in
            let owner = self
            Task { @MainActor in
                guard let self = owner else { return }
                if self.isPaused { self.resume() } else { self.play() }
            }
        }
        register(center.pauseCommand) { [weak self] in
            let owner = self
            Task { @MainActor in owner?.pause() }
        }
        register(center.togglePlayPauseCommand) { [weak self] in
            let owner = self
            Task { @MainActor in
                guard let self = owner else { return }
                if self.isPlaying { self.pause() } else if self.isPaused { self.resume() } else { self.play() }
            }
        }
        register(center.nextTrackCommand) { [weak self] in
            let owner = self
            Task { @MainActor in owner?.skipForward() }
        }
        register(center.previousTrackCommand) { [weak self] in
            let owner = self
            Task { @MainActor in owner?.skipBackward() }
        }
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @Sendable () -> Void) {
        command.isEnabled = true
        let token = command.addTarget(handler: Self.commandHandler(action))
        commandTargets.append((command, token))
    }

    // built outside the main actor because MediaPlayer calls handlers from its own queue
    private nonisolated static func commandHandler(
        _ action: @escaping @Sendable () -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            action()
            return .success
        }
    }

    private func removeRemoteCommands() {
        for target in commandTargets {
            target.command.removeTarget(target.token)
            target.command.isEnabled = false
        }
        commandTargets.removeAll()
    }

    private func updateNowPlaying() {
        guard isSessionActive else { return }
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Orbit"
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: title.isEmpty ? "Reader" : title,
            MPMediaItemPropertyArtist: appName,
            MPMediaItemPropertyAlbumTrackNumber: position + 1,
            MPMediaItemPropertyAlbumTrackCount: segments.count,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyPlaybackProgress: Float(progress),
            MPNowPlayingInfoPropertyIsLiveStream: false
        ]
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : (isPaused ? .paused : .stopped)
    }
}

// the renders in flight for one run; cancelling it drops them all.
private final class RenderQueue {
    var tasks: [Int: Task<SpeechClip, Error>] = [:]

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}

nonisolated struct ReadAloudVoiceOption: Identifiable, Hashable {
    var id: String
    var name: String
    var language: String
    /// "Premium", "Enhanced" or "Standard".
    var qualityLabel: String
}
