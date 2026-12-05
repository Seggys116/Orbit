import SwiftUI
import UIKit
import WebKit

// a boost's own css or javascript, for ipad. css restyles the page as it is typed; javascript runs from the next load,
// so applying it loads the page again.
struct BoostCodeEditor: View {
    enum Kind {
        case css
        case javaScript

        var title: String { self == .css ? "CSS" : "JavaScript" }
    }

    @Environment(MobileBrowser.self) private var browser
    var boostID: UUID
    var kind: Kind
    var zapTab: WebTab?

    @State private var buffer = ""
    @State private var hasLoaded = false
    @State private var commitTask: Task<Void, Never>?

    private var store: BoostStore { browser.services.boostStore }

    private var stored: String {
        guard let boost = store.boost(boostID) else { return "" }
        return kind == .css ? boost.customCSS : boost.customJavaScript
    }

    var body: some View {
        CodeTextView(text: $buffer)
            .ignoresSafeArea(.container, edges: .bottom)
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if kind == .javaScript {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") {
                            store.updateBoost(boostID) { $0.customJavaScript = buffer }
                            zapTab?.webView.reload()
                        }
                        .disabled(buffer == stored)
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                Text(kind == .css ? "Applies to the page as you type." : "Runs when the page loads. Apply to load the page again with it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                buffer = stored
            }
            .onChange(of: buffer) { _, value in
                guard kind == .css, value != stored else { return }
                commitTask?.cancel()
                commitTask = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    store.updateBoost(boostID) { $0.customCSS = value }
                }
            }
            .onDisappear {
                commitTask?.cancel()
                if kind == .css, buffer != stored {
                    store.updateBoost(boostID) { $0.customCSS = buffer }
                }
            }
    }
}

// a plain monospaced text view: no autocorrection, smart quotes or capitals, which would break code.
private struct CodeTextView: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.keyboardType = .asciiCapable
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.delegate = context.coordinator
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
        }
    }
}
