import AVFoundation
import SwiftUI
import UIKit

// the voice Read Aloud speaks with: which engine, and the models, key and voices that engine needs.
struct VoicesSettingsView: View {
    private let store = KokoroModelStore.shared

    @State private var engine = SpeechSettings.engine
    @State private var kokoroModel = SpeechSettings.kokoroModel
    @State private var openAIVoice = SpeechSettings.openAIVoice
    @State private var voiceRevision = 0
    @State private var hasKey = SpeechKeyStore.hasOpenAIKey
    @State private var keyInput = ""
    @State private var keyStatus: String?
    @State private var isTestingKey = false
    @State private var modelToDelete: KokoroModel?
    @State private var cellularModel: KokoroModel?
    @State private var confirmingDeleteAll = false
    @State private var systemVoices = VoicesSettingsView.currentSystemVoices()
    @AppStorage(ReaderSettings.speechVoiceKey, store: OrbitDefaults.standard) private var systemVoiceID: String?

    var body: some View {
        Form {
            engineSection
            switch engine {
            case .kokoro:
                kokoroModelSection
                kokoroDownloadsSection
                kokoroVoiceSections
                kokoroStorageSection
            case .openAI:
                openAIKeySection
                openAIVoiceSection
            case .system:
                systemSection
            }
        }
        .navigationTitle("Voices")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refresh() }
        .onAppear { systemVoices = Self.currentSystemVoices() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            systemVoices = Self.currentSystemVoices()
            Task { await store.refresh() }
        }
        .confirmationDialog(
            "Delete \(modelToDelete?.displayName ?? "this voice")?",
            isPresented: Binding(get: { modelToDelete != nil }, set: { if !$0 { modelToDelete = nil } }),
            titleVisibility: .visible,
            presenting: modelToDelete
        ) { model in
            Button("Delete Download", role: .destructive) { Task { await store.delete(model) } }
        } message: { _ in
            Text("You can download it again later.")
        }
        .confirmationDialog(
            "Delete all voice downloads?",
            isPresented: $confirmingDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete All Voice Downloads", role: .destructive) { Task { await store.deleteAll() } }
        } message: {
            Text("Frees \(VoiceDownloads.sizeText(store.totalBytesOnDisk)). Voices download again the next time you read aloud.")
        }
        .confirmationDialog(
            "Download on cellular?",
            isPresented: Binding(get: { cellularModel != nil }, set: { if !$0 { cellularModel = nil } }),
            titleVisibility: .visible,
            presenting: cellularModel
        ) { model in
            Button("Download") { store.download(model) }
        } message: { model in
            Text("\(model.displayName) is \(VoiceDownloads.sizeText(model.expectedBytes ?? 0)). Your mobile data plan may be charged.")
        }
    }

    // MARK: engine

    private var engineSection: some View {
        Section {
            Picker("Engine", selection: Binding(get: { engine }, set: { engine = $0; SpeechSettings.engine = $0 })) {
                Text("Kokoro (On This \(VoiceDownloads.deviceName))").tag(SpeechEngineKind.kokoro)
                Text("OpenAI").tag(SpeechEngineKind.openAI)
                Text("System Voices").tag(SpeechEngineKind.system)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Engine")
        } footer: {
            Text(engineDescription)
        }
    }

    private var engineDescription: String {
        switch engine {
        case .kokoro:
            return "Natural voices that run on this \(VoiceDownloads.deviceName). They need no account and no connection once downloaded."
        case .openAI:
            return "The most lifelike voices. They need your own OpenAI key and a connection."
        case .system:
            return "The voices that come with iOS. They work offline and start at once."
        }
    }

    // MARK: kokoro

    private var kokoroModelSection: some View {
        Section("English Model") {
            Picker("English Model", selection: Binding(get: { kokoroModel }, set: { kokoroModel = $0; SpeechSettings.kokoroModel = $0 })) {
                ForEach(KokoroModelChoice.allCases, id: \.self) { choice in
                    Text("\(choice.displayName) (\(Self.sizeText(for: choice)))").tag(choice)
                }
            }
        }
    }

    private static func sizeText(for choice: KokoroModelChoice) -> String {
        let bytes = KokoroModelStore.catalog.first { $0.language == .english && $0.choice == choice }?.expectedBytes
        return bytes.map(VoiceDownloads.sizeText) ?? "size unknown"
    }

    private var kokoroDownloadsSection: some View {
        Section {
            ForEach(KokoroModelStore.catalog) { model in
                KokoroModelRow(
                    model: model,
                    state: store.state(of: model),
                    onDownload: { requestDownload(model) },
                    onCancel: { store.cancelDownload(model) },
                    onDelete: { modelToDelete = model }
                )
            }
        } header: {
            Text("Voice Downloads")
        } footer: {
            Text("Choose which languages to keep on this \(VoiceDownloads.deviceName). Swipe a downloaded voice to delete it.")
        }
    }

    private func requestDownload(_ model: KokoroModel) {
        if VoiceDownloads.needsCellularWarning(model) {
            cellularModel = model
        } else {
            store.download(model)
        }
    }

    @ViewBuilder
    private var kokoroVoiceSections: some View {
        let downloaded = KokoroLanguage.allCases.filter { family in
            KokoroModelStore.catalog.contains { model in
                guard model.language == family, case .downloaded = store.state(of: model) else { return false }
                return true
            }
        }
        ForEach(downloaded, id: \.self) { family in
            Section {
                Picker("Voice", selection: Binding(
                    get: {
                        _ = voiceRevision
                        return SpeechSettings.kokoroVoice(for: family.languageCode)
                    },
                    set: {
                        SpeechSettings.setKokoroVoice($0, for: family.languageCode)
                        voiceRevision += 1
                    }
                )) {
                    ForEach(family.voices, id: \.self) { Text(KokoroVoiceName.display($0)).tag($0) }
                }
            } header: {
                Text("\(family.displayName) Voice")
            }
        }
    }

    private var kokoroStorageSection: some View {
        Section {
            LabeledContent("Storage Used", value: VoiceDownloads.sizeText(store.totalBytesOnDisk))
            Button("Delete All Voice Downloads", role: .destructive) { confirmingDeleteAll = true }
                .disabled(store.totalBytesOnDisk == 0)
        } footer: {
            Text("Kokoro runs on this \(VoiceDownloads.deviceName). Nothing you read is sent anywhere.")
        }
    }

    // MARK: openai

    private var openAIKeySection: some View {
        Section {
            SecureField("API Key", text: $keyInput)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(saveKey)
            LabeledContent("Saved Key", value: hasKey ? "On this \(VoiceDownloads.deviceName)" : "None")
            Button("Save Key", action: saveKey)
                .disabled(trimmedKey.isEmpty)
            Button {
                Task { await testKey() }
            } label: {
                HStack {
                    Text("Test")
                    Spacer()
                    if isTestingKey { ProgressView() }
                }
            }
            .disabled(isTestingKey || (trimmedKey.isEmpty && !hasKey))
            if hasKey {
                Button("Remove Key", role: .destructive) {
                    SpeechKeyStore.removeOpenAIKey()
                    hasKey = false
                    keyStatus = nil
                }
            }
            if let keyStatus {
                Text(keyStatus).foregroundStyle(.secondary)
            }
        } header: {
            Text("OpenAI Key")
        } footer: {
            Text(String(
                format: "About $%.2f per minute of speech, billed to your OpenAI account. %@ Text you read aloud is sent to OpenAI. The key stays in the keychain on this %@.",
                OpenAIRealtimeSpeechEngine.approximateCostPerMinuteUSD,
                OpenAIRealtimeSpeechEngine.disclosure,
                VoiceDownloads.deviceName
            ))
        }
    }

    private var trimmedKey: String { keyInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func saveKey() {
        guard !trimmedKey.isEmpty else { return }
        SpeechKeyStore.setOpenAIKey(trimmedKey)
        keyInput = ""
        hasKey = SpeechKeyStore.hasOpenAIKey
        keyStatus = "Key saved."
    }

    private func testKey() async {
        let key = trimmedKey.isEmpty ? (SpeechKeyStore.openAIKey ?? "") : trimmedKey
        isTestingKey = true
        defer { isTestingKey = false }
        switch await OpenAIRealtimeSpeechEngine.validateKey(key) {
        case .success:
            keyStatus = "The key works."
        case .failure(let error):
            switch error {
            case .missingKey: keyStatus = "Enter a key first."
            case .network(let detail): keyStatus = "Couldn't reach OpenAI: \(detail)"
            case .failed(let detail): keyStatus = detail
            case .notReady, .unfaithful: keyStatus = "The key couldn't be tested."
            }
        }
    }

    private var openAIVoiceSection: some View {
        Section("Voice") {
            Picker("Voice", selection: Binding(get: { openAIVoice }, set: { openAIVoice = $0; SpeechSettings.openAIVoice = $0 })) {
                ForEach(OpenAIRealtimeSpeechEngine.voices, id: \.self) { voice in
                    HStack {
                        Text(voice.capitalized)
                        if OpenAIRealtimeSpeechEngine.recommendedVoices.contains(voice) {
                            Spacer(minLength: 8)
                            Text("Recommended").foregroundStyle(.secondary)
                        }
                    }
                    .tag(voice)
                }
            }
        }
    }

    // MARK: system

    private var systemSection: some View {
        Section {
            Picker("Voice", selection: $systemVoiceID) {
                Text("Best Available (Matches the Page)").tag(String?.none)
                ForEach(systemVoiceOptions(keeping: systemVoiceID)) { voice in
                    HStack {
                        Text(voice.name)
                        if voice.qualityLabel != "Standard" {
                            Spacer(minLength: 8)
                            Text(voice.qualityLabel).foregroundStyle(.secondary)
                        }
                    }
                    .tag(Optional(voice.id))
                }
            }
        } header: {
            Text("System Voice")
        } footer: {
            Text("Premium and Enhanced voices sound the most natural. Download them in Settings > Accessibility > Spoken Content > Voices. If you choose a Siri voice there, Read Aloud uses it while VoiceOver is on.")
        }
    }

    private static func currentSystemVoices() -> [ReadAloudVoiceOption] {
        ReadAloudController.availableVoices(for: Locale.current.language.languageCode?.identifier)
    }

    // the device language's voices, plus the one already chosen even if it belongs to another language.
    private func systemVoiceOptions(keeping chosen: String?) -> [ReadAloudVoiceOption] {
        var list = systemVoices
        if let chosen, !list.contains(where: { $0.id == chosen }), let voice = AVSpeechSynthesisVoice(identifier: chosen) {
            let label: String
            switch voice.quality {
            case .premium: label = "Premium"
            case .enhanced: label = "Enhanced"
            default: label = "Standard"
            }
            list.append(ReadAloudVoiceOption(id: voice.identifier, name: voice.name, language: voice.language, qualityLabel: label))
        }
        return list
    }
}

private struct KokoroModelRow: View {
    var model: KokoroModel
    var state: KokoroModelState
    var onDownload: () -> Void
    var onCancel: () -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(isFailed ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                }
                Spacer(minLength: 8)
                trailing
            }
            if case .downloading(let fraction) = state {
                if let fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if case .downloaded = state {
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Delete") { if case .downloaded = state { onDelete() } }
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private var detail: String {
        switch state {
        case .notDownloaded:
            return model.expectedBytes.map(VoiceDownloads.sizeText) ?? "Size shown after download"
        case .downloading(let fraction):
            guard let fraction else { return "Downloading" }
            return "Downloading \(Int((fraction * 100).rounded()))%"
        case .downloaded(let bytes):
            return "Downloaded \u{00B7} \(VoiceDownloads.sizeText(bytes))"
        case .failed(let message):
            return message
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case .notDownloaded, .failed:
            Button(isFailed ? "Try Again" : "Download", action: onDownload)
                .buttonStyle(.borderless)
        case .downloading:
            Button("Cancel", role: .cancel, action: onCancel)
                .buttonStyle(.borderless)
        case .downloaded:
            EmptyView()
        }
    }
}
