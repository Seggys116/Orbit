import AppKit
import SwiftUI

// laid over one pane's page; empty (and so invisible to clicks) until a reader or a notice is up for the tab.
struct ReaderPaneOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tab: Tab

    var body: some View {
        let coordinator = ReaderCoordinator.shared
        let session = coordinator.sessions[tab.id]
        let presented = session?.isPresented == true
        let notice = coordinator.notice?.tabID == tab.id ? coordinator.notice : nil
        ZStack {
            if presented, let session {
                ReaderSurfaceView(session: session)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.99)))
            }
            if let notice {
                ReaderNoticeView(text: notice.text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? OrbitMotion.fade : OrbitMotion.standard, value: presented)
        .animation(OrbitMotion.fade, value: notice?.id)
    }
}

private struct ReaderNoticeView: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
            .allowsHitTesting(false)
            .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}

private struct ReaderSurfaceView: View {
    var session: ReaderSession

    @State private var showsAppearance = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(nsColor: .textBackgroundColor)
            ReaderWebViewHost(webView: session.webView)
                .opacity(session.hasRendered ? 1 : 0)
                .animation(OrbitMotion.fade, value: session.hasRendered)
            if !session.hasRendered {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Preparing Reader")
            }
            controls
            if let model = session.downloadPrompt {
                Color.black.opacity(0.12)
                KokoroDownloadPromptView(session: session, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
        }
        .animation(OrbitMotion.fade, value: session.downloadPrompt?.id)
        .onExitCommand { session.requestClose() }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            ReaderGlassButton(symbol: "textformat.size", label: "Reader appearance") {
                showsAppearance.toggle()
            }
            .popover(isPresented: $showsAppearance, arrowEdge: .bottom) {
                ReaderAppearanceControls(session: session)
            }
            ReaderGlassButton(
                symbol: "speaker.wave.2",
                label: session.isReadingAloud ? "Stop Reading Aloud" : "Read Aloud"
            ) {
                session.toggleReadAloud()
            }
            ReaderGlassButton(symbol: "xmark", label: "Hide Reader") {
                session.requestClose()
            }
        }
        .padding(3)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
        .padding(.top, 12)
        .padding(.trailing, 14)
    }
}

// asked the first time Read Aloud needs a voice that is not on this Mac yet.
private struct KokoroDownloadPromptView: View {
    var session: ReaderSession
    var model: KokoroModel

    private var state: KokoroModelState { KokoroModelStore.shared.state(of: model) }

    private var title: String {
        guard let bytes = model.expectedBytes else { return "Download the Kokoro voice to read aloud on this Mac" }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "Download the Kokoro voice (\(size)) to read aloud on this Mac"
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            switch state {
            case .downloading(let fraction):
                VStack(spacing: 6) {
                    if let fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text("Downloading, then reading starts")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Downloading the Kokoro voice")
                Button("Cancel") { session.cancelDownloadPrompt() }
                    .keyboardShortcut(.cancelAction)
            case .failed(let message):
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                actions(downloadTitle: "Try Again")
            case .notDownloaded, .downloaded:
                actions(downloadTitle: "Download")
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)
        .accessibilityElement(children: .contain)
    }

    private func actions(downloadTitle: String) -> some View {
        VStack(spacing: 8) {
            Button(downloadTitle) { session.confirmDownloadPrompt() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            Button("Use System Voice Instead") { session.useSystemVoiceInstead() }
            Button("Cancel") { session.cancelDownloadPrompt() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.regular)
    }
}

private struct ReaderWebViewHost: NSViewRepresentable {
    let webView: ReaderWebView

    func makeNSView(context: Context) -> ReaderWebView { webView }

    func updateNSView(_ nsView: ReaderWebView, context: Context) {}
}

private struct ReaderAppearanceControls: View {
    var session: ReaderSession

    var body: some View {
        let appearance = session.appearance
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                ForEach(ReaderTheme.allCases, id: \.self) { theme in
                    swatch(theme, isSelected: appearance.theme == theme)
                }
            }

            Picker("Typeface", selection: Binding(
                get: { appearance.typeface },
                set: { newValue in session.updateAppearance { $0.typeface = newValue } }
            )) {
                ForEach(ReaderTypeface.allCases, id: \.self) { face in
                    Text(face.displayName).tag(face)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Typeface")

            HStack(spacing: 0) {
                Button {
                    session.updateAppearance { $0.fontSize -= ReaderSession.fontSizeStep }
                } label: {
                    Text("A").font(.system(size: 13)).frame(maxWidth: .infinity, minHeight: 32)
                }
                .disabled(appearance.fontSize <= 14)
                .accessibilityLabel("Smaller text")
                Divider().frame(height: 18)
                Button {
                    session.updateAppearance { $0.fontSize += ReaderSession.fontSizeStep }
                } label: {
                    Text("A").font(.system(size: 21)).frame(maxWidth: .infinity, minHeight: 32)
                }
                .disabled(appearance.fontSize >= 30)
                .accessibilityLabel("Larger text")
            }
            .buttonStyle(.plain)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityValue("Text size \(Int(appearance.fontSize))")
        }
        .padding(16)
        .frame(width: 300)
    }

    private func swatch(_ theme: ReaderTheme, isSelected: Bool) -> some View {
        Button {
            session.updateAppearance { $0.theme = theme }
        } label: {
            fill(for: theme)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.secondary.opacity(0.45), lineWidth: 1))
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(checkColor(for: theme))
                    }
                }
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.displayName)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func fill(for theme: ReaderTheme) -> some View {
        switch theme {
        case .automatic:
            HStack(spacing: 0) {
                Color.white
                Color(white: 0.14)
            }
        case .light: Color.white
        case .sepia: Color(red: 0.957, green: 0.925, blue: 0.847)
        case .dark: Color(white: 0.14)
        }
    }

    private func checkColor(for theme: ReaderTheme) -> Color {
        switch theme {
        case .automatic: return .gray
        case .light, .sepia: return .black
        case .dark: return .white
        }
    }
}
