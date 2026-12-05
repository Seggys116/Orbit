import SwiftUI

// bottom of the content card; shows for whichever reader in this window is being read aloud.
struct ReadAloudMiniPlayerHost: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let session = ReaderCoordinator.shared.speakingSession(in: env)
        ZStack {
            if let session {
                ReadAloudMiniPlayerView(session: session)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 14)
        .animation(.easeOut(duration: 0.2), value: session?.tabID)
    }
}

private struct ReadAloudMiniPlayerView: View {
    var session: ReaderSession

    private var controller: ReadAloudController { session.readAloud }

    var body: some View {
        content
            .padding(.horizontal, 6)
            .frame(height: 40)
            .background(.regularMaterial, in: Capsule())
            .overlay(alignment: .bottom) { progressHairline }
            .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Read Aloud")
            .onChange(of: announcement) { _, text in
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
            .onChange(of: controller.phase) { _, _ in session.syncPlayerClearance() }
    }

    @ViewBuilder
    private var content: some View {
        switch controller.phase {
        case .preparing(let message, let fraction):
            HStack(spacing: 8) {
                if let fraction {
                    ProgressView(value: fraction)
                        .frame(width: 80)
                        .accessibilityLabel(message)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(message)
                    .font(.system(size: 12))
                    .lineLimit(1)
                ReaderGlassButton(symbol: "xmark", label: "Cancel") {
                    controller.stop()
                }
            }
            .padding(.leading, 10)
        case .failed(let message):
            HStack(spacing: 8) {
                Text(message)
                    .font(.system(size: 12))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320, alignment: .leading)
                if message.contains("Settings > Voices") {
                    Button("Open Voices Settings") {
                        SettingsWindowController.show(pane: .voices)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                ReaderGlassButton(symbol: "xmark", label: "Close") {
                    controller.stop()
                }
            }
            .padding(.leading, 12)
        case .idle, .playing, .paused:
            transport
        }
    }

    private var transport: some View {
        HStack(spacing: 2) {
            ReaderGlassButton(symbol: "backward.fill", label: "Previous paragraph") {
                controller.skipBackward()
            }
            ReaderGlassButton(
                symbol: controller.isPlaying ? "pause.fill" : "play.fill",
                label: controller.isPlaying ? "Pause" : "Play"
            ) {
                if controller.isPlaying { controller.pause() } else { controller.resume() }
            }
            ReaderGlassButton(symbol: "forward.fill", label: "Next paragraph") {
                controller.skipForward()
            }
            rateMenu
            ReaderGlassButton(symbol: "xmark", label: "Stop reading aloud") {
                controller.stop()
            }
        }
    }

    // a download and a failure are announced; the speech itself says reading has begun, and the pauses between sentences stay quiet.
    private var announcement: String? {
        switch controller.phase {
        case .preparing(_, let fraction): return fraction == nil ? nil : "Downloading voice"
        case .failed(let message): return message
        case .idle, .playing, .paused: return nil
        }
    }

    private var progressHairline: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(.primary.opacity(0.45))
                .frame(width: proxy.size.width * min(max(controller.progress, 0), 1), height: 1)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var rateMenu: some View {
        OrbitMenuButton(entries: {
            ReaderSession.speechRates.map { rate in
                .item(OrbitContextMenuItem(title: Self.rateLabel(rate), isChecked: rate == session.speechRate) {
                    session.setSpeechRate(rate)
                })
            }
        }, preferredDirection: .up) {
            Text(Self.rateLabel(session.speechRate))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .frame(minWidth: 40, minHeight: 30)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Speaking rate")
        .accessibilityValue(Self.rateLabel(session.speechRate))
        .orbitTooltip("Speaking rate")
    }

    static func rateLabel(_ rate: Double) -> String {
        "\(String(format: "%g", rate))x"
    }
}

// a round icon button with the hover wash and pressed dip a standard toolbar button has.
struct ReaderGlassButton: View {
    var symbol: String
    var label: String
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(ReaderGlassButtonStyle(isHovering: isHovering))
        .onHover { isHovering = $0 }
        .accessibilityLabel(label)
        .orbitTooltip(label)
    }
}

private struct ReaderGlassButtonStyle: ButtonStyle {
    var isHovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(Circle().fill(.primary.opacity(configuration.isPressed ? 0.16 : (isHovering ? 0.08 : 0))))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
