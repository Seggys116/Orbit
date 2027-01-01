import SwiftUI

// the read aloud controls, kept on screen after the reader closes until the reading is stopped. it sits over the page
// pane of the window that started it, above the bottom bar, the home indicator and the keyboard, and off the fold.
struct ReadAloudMiniPlayerHost: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.duoPosture) private var posture
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let center = ReaderCenter.shared
        let shows = center.shows(in: browser)
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            let size = CGSize(width: proxy.size.width + safe.leading + safe.trailing, height: proxy.size.height + safe.top + safe.bottom)
            let pane = Self.pane(size: size, safe: safe, fold: posture.fold, mirrored: layoutDirection == .rightToLeft)
            // the bar floats above the page on the phone; elsewhere only the page's own small domain pill is down there.
            let clearance: CGFloat = browser.usesPhoneBar ? 68 : 54
            let bottomGap = (posture.fold?.axis == .stacked ? 0 : safe.bottom) + clearance
            ZStack(alignment: .topLeading) {
                if shows {
                    ReadAloudMiniPlayer(browser: browser)
                        .padding(.horizontal, 12)
                        .padding(.bottom, bottomGap)
                        .frame(width: pane.width, height: pane.height, alignment: .bottom)
                        .offset(x: pane.minX, y: pane.minY)
                        .transition(MobileMotion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .ignoresSafeArea()
        }
        .allowsHitTesting(shows)
        .animation(MobileMotion.reduceMotion ? MobileMotion.crossfade : MobileMotion.standard, value: shows)
        // voices settings and the engine scan for themselves, so disk is only read once there is something to play.
        .task(id: shows) {
            guard shows else { return }
            await KokoroModelStore.shared.refresh()
        }
        .onChange(of: announcement) { _, text in
            guard shows, let text else { return }
            UIAccessibility.post(notification: .announcement, argument: text)
        }
        .sheet(item: Binding(
            get: { center.hostsDownloadSheet(browser) ? center.pendingDownload : nil },
            set: { if $0 == nil { center.cancelPendingDownload() } }
        )) { request in
            VoiceDownloadSheet(request: request)
                .presentationDetents([.medium])
                .hidesStatusBarOnDuo()
        }
    }

    // what VoiceOver hears as the read moves between loading, playing and failing. download progress is not repeated.
    private var announcement: String? {
        switch ReaderCenter.shared.controller.phase {
        case .preparing(let message, let fraction): return fraction == nil ? message : "Downloading voice"
        case .failed(let message): return message
        case .playing: return "Reading aloud"
        case .paused: return "Paused"
        case .idle: return nil
        }
    }

    // the page's side of the fold, inside the window's safe area.
    static func pane(size: CGSize, safe: EdgeInsets, fold: DuoFold?, mirrored: Bool) -> CGRect {
        var rect = CGRect(origin: .zero, size: size)
        if let fold {
            let frames = DuoPanes<EmptyView, EmptyView>.frames(fold: fold, size: size, mirrored: mirrored)
            rect = fold.axis == .sideBySide ? frames.second : frames.first
        }
        let usable = CGRect(x: safe.leading, y: 0, width: max(0, size.width - safe.leading - safe.trailing), height: size.height)
        let clipped = rect.intersection(usable)
        return clipped.isNull ? rect : clipped
    }
}

struct ReadAloudMiniPlayer: View {
    var browser: MobileBrowser

    var body: some View {
        let center = ReaderCenter.shared
        let controller = center.controller
        Group {
            switch controller.phase {
            case .preparing(let message, let fraction):
                preparing(message: message, fraction: fraction)
            case .failed(let message):
                failed(message: message)
            case .idle, .playing, .paused:
                transport(center: center, controller: controller)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .frame(minHeight: 56)
        .frame(maxWidth: 480)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(.primary.opacity(0.35))
                .frame(height: 1)
                .scaleEffect(x: max(controller.progress, 0.001), y: 1, anchor: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.bottom, 3)
                .opacity(controller.isPlaying || controller.isPaused ? 1 : 0)
                .accessibilityHidden(true)
        }
    }

    // a voice loading, or downloading for the first time: what it is doing, and a way out.
    private func preparing(message: String, fraction: Double?) -> some View {
        HStack(spacing: 12) {
            if fraction == nil { ProgressView().padding(.leading, 12) }
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                if let fraction { ProgressView(value: fraction) }
            }
            .padding(.leading, fraction == nil ? 0 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel") { ReaderCenter.shared.stop() }
                .font(.subheadline)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
                .padding(.trailing, 6)
        }
    }

    private func failed(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(.footnote)
                    .lineLimit(3)
                if message.contains("Settings > Voices") {
                    Button("Open Voices Settings") {
                        ReaderCenter.shared.stop()
                        browser.settingsRoute = .voices
                        browser.isSettingsPresented = true
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            control("xmark", label: "Close") { ReaderCenter.shared.stop() }
        }
    }

    private func transport(center: ReaderCenter, controller: ReadAloudController) -> some View {
        HStack(spacing: 0) {
            Button {
                center.reveal(in: browser)
            } label: {
                Text(controller.title.isEmpty ? "Reading aloud" : controller.title)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.leading, 6)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Open Reader")
            .accessibilityValue(controller.title)

            control("backward.fill", label: "Previous Paragraph") { controller.skipBackward() }
            control(controller.isPlaying ? "pause.fill" : "play.fill", label: controller.isPlaying ? "Pause" : "Play") {
                center.togglePlayback()
            }
            control("forward.fill", label: "Next Paragraph") { controller.skipForward() }

            Menu {
                Picker("Speed", selection: Binding(get: { center.speed }, set: { center.setSpeed($0) })) {
                    ForEach(ReaderCenter.speeds, id: \.self) { Text(ReaderCenter.speedText($0)).tag($0) }
                }
            } label: {
                Text(ReaderCenter.speedText(center.speed))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Speed")
            .accessibilityValue(ReaderCenter.speedText(center.speed))

            control("xmark", label: "Stop Reading Aloud") { center.stop() }
        }
    }

    private func control(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
    }
}

// the first read with Kokoro, before its voice is on the device. reading starts by itself when the download finishes.
struct VoiceDownloadSheet: View {
    var request: ReaderCenter.PendingVoiceDownload
    private let store = KokoroModelStore.shared
    @State private var confirmingCellular = false

    var body: some View {
        let state = store.state(of: request.model)
        let isDownloaded: Bool = {
            if case .downloaded = state { return true }
            return false
        }()
        VStack(spacing: 18) {
            Image(systemName: "waveform")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Kokoro runs on this \(VoiceDownloads.deviceName). Nothing you read is sent anywhere.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            switch state {
            case .downloading(let fraction):
                VStack(spacing: 10) {
                    if let fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                    Text("Downloading. Reading starts when it finishes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Cancel") {
                        store.cancelDownload(request.model)
                        ReaderCenter.shared.cancelPendingDownload()
                    }
                }
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                actions
            case .notDownloaded, .downloaded:
                actions
            }
        }
        .padding(24)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: isDownloaded) { _, done in
            if done { ReaderCenter.shared.resumePendingDownload() }
        }
        .confirmationDialog("Download on cellular?", isPresented: $confirmingCellular, titleVisibility: .visible) {
            Button("Download") { store.download(request.model) }
        } message: {
            Text("This voice is \(VoiceDownloads.sizeText(request.bytes)). Your mobile data plan may be charged.")
        }
    }

    private var title: String {
        request.bytes > 0 ? "Download the Kokoro voice (\(VoiceDownloads.sizeText(request.bytes)))" : "Download the Kokoro voice"
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button {
                if VoiceDownloads.needsCellularWarning(request.model) {
                    confirmingCellular = true
                } else {
                    store.download(request.model)
                }
            } label: {
                Text("Download").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            Button {
                SpeechSettings.engine = .system
                ReaderCenter.shared.resumePendingDownload()
            } label: {
                Text("Use System Voice Instead").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            Button("Cancel") { ReaderCenter.shared.cancelPendingDownload() }
                .frame(minHeight: 44)
        }
    }
}
