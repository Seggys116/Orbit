import AppKit
import AVFoundation
import SwiftUI

// the voices Read Aloud can use; sits beside Assist because the Kokoro and OpenAI voices are AI voices.
struct VoicesSettingsPane: View {
    private enum KeyResult: Equatable {
        case works
        case failed(String)
    }

    private let store = KokoroModelStore.shared

    @State private var engine = SpeechSettings.engine
    @State private var kokoroModel = SpeechSettings.kokoroModel
    @State private var kokoroVoices = VoicesSettingsPane.currentKokoroVoices()
    @State private var openAIVoice = SpeechSettings.openAIVoice
    @State private var apiKey = SpeechKeyStore.openAIKey ?? ""
    @State private var keyResult: KeyResult?
    @State private var isTestingKey = false
    @State private var pendingDelete: KokoroModel?
    @State private var confirmsDeleteAll = false
    @State private var systemVoiceIdentifier: String? = VoicesSettingsPane.installedVoiceIdentifier()
    @State private var systemVoices = VoicesSettingsPane.systemVoiceOptions()
    @State private var hasHighQualityVoice = ReadAloudController.hasHighQualityVoice(for: VoicesSettingsPane.systemLanguage)

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionStackSpacing) {
            Text("Voices").font(.system(size: 20, weight: .bold))

            Text("Part of Assist. These voices read pages aloud from Reader.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            OrbitSettingsSection(title: "Engine") {
                ForEach(SpeechEngineKind.allCases, id: \.self) { kind in
                    engineRow(kind)
                }
            }
            .onChange(of: engine) { _, newValue in SpeechSettings.engine = newValue }

            switch engine {
            case .kokoro: kokoroSections
            case .openAI: openAISection
            case .system: systemSection
            }
        }
        .onAppear {
            engine = SpeechSettings.engine
            kokoroModel = SpeechSettings.kokoroModel
            kokoroVoices = Self.currentKokoroVoices()
            apiKey = SpeechKeyStore.openAIKey ?? ""
            systemVoices = Self.systemVoiceOptions()
            hasHighQualityVoice = ReadAloudController.hasHighQualityVoice(for: Self.systemLanguage)
            Task { await store.refresh() }
        }
        .confirmationDialog(
            "Delete \(pendingDelete?.displayName ?? "this voice")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let model = pendingDelete { Task { await store.delete(model) } }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("You can download it again later.")
        }
        .confirmationDialog("Delete all voice downloads?", isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { Task { await store.deleteAll() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can download them again later.")
        }
    }

    // MARK: - engine

    private func description(of kind: SpeechEngineKind) -> String {
        switch kind {
        case .kokoro: return "Natural voices that run on this Mac. Nothing you read is sent anywhere."
        case .openAI: return "Expressive voices from your OpenAI account. Text you read is sent to OpenAI."
        case .system: return "The voices built into macOS. Always available."
        }
    }

    private func engineRow(_ kind: SpeechEngineKind) -> some View {
        let isSelected = engine == kind
        return Button {
            engine = kind
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.system(size: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.displayName)
                        .font(.system(size: OrbitControlMetrics.settingsRowTitleFontSize, weight: .medium))
                    Text(description(of: kind))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.displayName)
        .accessibilityHint(description(of: kind))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Kokoro

    @ViewBuilder
    private var kokoroSections: some View {
        OrbitSettingsSection(title: "Kokoro") {
            OrbitSettingsRow(title: "English model", description: "Compact is smaller. Standard uses the GPU for the last stages.") {
                Picker("English model", selection: $kokoroModel) {
                    ForEach(KokoroModelChoice.allCases, id: \.self) { choice in
                        Text("\(choice.displayName), \(Self.sizeText(englishModel(choice)?.expectedBytes) ?? "size shown after download")")
                            .tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200)
            }
            .onChange(of: kokoroModel) { _, newValue in SpeechSettings.kokoroModel = newValue }

            ForEach(KokoroModelStore.catalog) { model in
                modelRow(model)
            }
        }

        let downloaded = downloadedLanguages
        if !downloaded.isEmpty {
            OrbitSettingsSection(title: "Kokoro voices") {
                ForEach(downloaded, id: \.self) { family in
                    OrbitSettingsRow(title: family.displayName) {
                        Picker(family.displayName, selection: voiceBinding(for: family)) {
                            ForEach(family.voices, id: \.self) { voice in
                                Text(Self.voiceLabel(voice)).tag(voice)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 200)
                    }
                }
            }
        }

        OrbitSettingsSection(title: "Storage") {
            OrbitSettingsValueRow(title: "Disk space used") {
                Text(ByteCountFormatter.string(fromByteCount: store.totalBytesOnDisk, countStyle: .file))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            OrbitSettingsActionRow {
                Text("Kokoro runs on this Mac. Nothing you read is sent anywhere.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                OrbitButton(title: "Delete All Voice Downloads", kind: .destructive, isCompact: true) {
                    confirmsDeleteAll = true
                }
                .disabled(!hasAnyDownload)
            }
        }
    }

    private func modelRow(_ model: KokoroModel) -> some View {
        let state = store.state(of: model)
        return OrbitSettingsActionRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName)
                    .font(.system(size: OrbitControlMetrics.settingsRowTitleFontSize, weight: .medium))
                Text(modelDetail(model, state))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } trailing: {
            modelControls(model, state)
        }
    }

    private func modelDetail(_ model: KokoroModel, _ state: KokoroModelState) -> String {
        switch state {
        case .notDownloaded:
            return Self.sizeText(model.expectedBytes) ?? "Size shown after download"
        case .downloading(let fraction):
            guard let fraction else { return "Downloading…" }
            return "Downloading, \(Int((fraction * 100).rounded()))%"
        case .downloaded(let bytes):
            return "Downloaded, \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        case .failed(let message):
            return message
        }
    }

    @ViewBuilder
    private func modelControls(_ model: KokoroModel, _ state: KokoroModelState) -> some View {
        switch state {
        case .notDownloaded:
            OrbitButton(title: "Download", kind: .secondary, isCompact: true) { store.download(model) }
                .accessibilityLabel("Download \(model.displayName)")
        case .failed:
            OrbitButton(title: "Try Again", kind: .secondary, isCompact: true) { store.download(model) }
                .accessibilityLabel("Try downloading \(model.displayName) again")
        case .downloading(let fraction):
            HStack(spacing: 10) {
                if let fraction {
                    ProgressView(value: fraction)
                        .frame(width: 110)
                        .accessibilityLabel("Downloading \(model.displayName)")
                        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
                } else {
                    ProgressView().controlSize(.small)
                }
                OrbitButton(title: "Cancel", kind: .secondary, isCompact: true) { store.cancelDownload(model) }
                    .accessibilityLabel("Cancel downloading \(model.displayName)")
            }
        case .downloaded:
            OrbitButton(title: "Delete", kind: .destructive, isCompact: true) { pendingDelete = model }
                .accessibilityLabel("Delete \(model.displayName)")
        }
    }

    private func englishModel(_ choice: KokoroModelChoice) -> KokoroModel? {
        KokoroModelStore.catalog.first { $0.language == .english && $0.choice == choice }
    }

    private var downloadedLanguages: [KokoroLanguage] {
        KokoroLanguage.allCases.filter { family in
            KokoroModelStore.catalog.contains { model in
                guard model.language == family else { return false }
                if case .downloaded = store.state(of: model) { return true }
                return false
            }
        }
    }

    private var hasAnyDownload: Bool {
        KokoroModelStore.catalog.contains { model in
            switch store.state(of: model) {
            case .downloaded, .downloading: return true
            case .notDownloaded, .failed: return false
            }
        }
    }

    private func voiceBinding(for family: KokoroLanguage) -> Binding<String> {
        Binding(
            get: { kokoroVoices[family] ?? family.defaultVoice },
            set: { newValue in
                kokoroVoices[family] = newValue
                SpeechSettings.setKokoroVoice(newValue, for: Self.languageCode(family))
            }
        )
    }

    private static func languageCode(_ family: KokoroLanguage) -> String {
        switch family {
        case .english: return "en"
        case .spanish: return "es"
        case .french: return "fr"
        case .japanese: return "ja"
        case .mandarin: return "zh"
        }
    }

    private static func currentKokoroVoices() -> [KokoroLanguage: String] {
        Dictionary(uniqueKeysWithValues: KokoroLanguage.allCases.map { ($0, SpeechSettings.kokoroVoice(for: languageCode($0))) })
    }

    private static func sizeText(_ bytes: Int64?) -> String? {
        bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    // "af_heart" reads as "Heart (US, female)": the first letter is the accent, the second the gender.
    static func voiceLabel(_ id: String) -> String {
        let parts = id.split(separator: "_", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 2, let accentCode = parts[0].first, let genderCode = parts[0].last else { return id }
        let accents: [Character: String] = ["a": "US", "b": "UK", "e": "Spanish", "f": "French", "j": "Japanese", "z": "Mandarin"]
        let genders: [Character: String] = ["f": "female", "m": "male"]
        let name = parts[1].replacingOccurrences(of: "_", with: " ").capitalized
        let details = [accents[accentCode], genders[genderCode]].compactMap { $0 }
        return details.isEmpty ? name : "\(name) (\(details.joined(separator: ", ")))"
    }

    // MARK: - OpenAI

    @ViewBuilder
    private var openAISection: some View {
        OrbitSettingsSection(title: "OpenAI") {
            OrbitSettingsRow(title: "API key", description: "Stored in your Keychain on this Mac.") {
                OrbitSecureField(
                    placeholder: "sk-…",
                    text: $apiKey,
                    accentColor: SettingsPalette.accent,
                    accessibilityLabel: "OpenAI API key"
                )
                .frame(width: SettingsMetrics.fieldColumnWidth, alignment: .leading)
            }
            .onChange(of: apiKey) { _, newValue in
                SpeechKeyStore.setOpenAIKey(newValue)
                keyResult = nil
            }

            OrbitSettingsActionRow {
                keyResultLabel
            } trailing: {
                HStack(spacing: 8) {
                    OrbitButton(title: isTestingKey ? "Testing…" : "Test", kind: .secondary, isCompact: true) { testKey() }
                        .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTestingKey)
                    OrbitButton(title: "Remove Key", kind: .secondary, isCompact: true) {
                        SpeechKeyStore.removeOpenAIKey()
                        apiKey = ""
                        keyResult = nil
                    }
                    .disabled(apiKey.isEmpty)
                }
            }

            if let assistKey = assistOpenAIKey {
                OrbitSettingsActionRow {
                    Text("Your Assist provider is OpenAI.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } trailing: {
                    OrbitButton(title: "Use my Assist OpenAI key", kind: .secondary, isCompact: true) {
                        SpeechKeyStore.setOpenAIKey(assistKey)
                        apiKey = assistKey
                    }
                }
            }
        }

        OrbitSettingsSection(title: "Voice") {
            OrbitSettingsRow(title: "Voice") {
                Picker("Voice", selection: $openAIVoice) {
                    ForEach(OpenAIRealtimeSpeechEngine.voices, id: \.self) { voice in
                        if OpenAIRealtimeSpeechEngine.recommendedVoices.contains(voice) {
                            Text("\(voice.capitalized)  \(Text("recommended").foregroundStyle(.secondary))").tag(voice)
                        } else {
                            Text(voice.capitalized).tag(voice)
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200)
            }
            .onChange(of: openAIVoice) { _, newValue in SpeechSettings.openAIVoice = newValue }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(format: "About $%.2f per minute of speech, billed to your OpenAI account.", OpenAIRealtimeSpeechEngine.approximateCostPerMinuteUSD))
                Text("Text you read aloud is sent to OpenAI.")
                Text(OpenAIRealtimeSpeechEngine.disclosure)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        }
    }

    @ViewBuilder
    private var keyResultLabel: some View {
        switch keyResult {
        case .works:
            Label("Key works", systemImage: "checkmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }

    private func testKey() {
        isTestingKey = true
        keyResult = nil
        let key = apiKey
        Task {
            let result = await OpenAIRealtimeSpeechEngine.validateKey(key)
            switch result {
            case .success: keyResult = .works
            case .failure(let error): keyResult = .failed(Self.message(for: error))
            }
            isTestingKey = false
        }
    }

    private static func message(for error: SpeechEngineError) -> String {
        switch error {
        case .missingKey: return "Enter a key first."
        case .network(let detail): return "Couldn't reach OpenAI: \(detail)"
        case .failed(let detail): return detail
        case .unfaithful: return "OpenAI answered with something other than the test text."
        case .notReady: return "OpenAI isn't ready to speak yet."
        }
    }

    // the Assist key is offered only when the Assist provider is OpenAI itself.
    private var assistOpenAIKey: String? {
        guard AssistSettings.providerKind == .openAICompatible,
              AssistProviderKind.requestURL(kind: .openAICompatible, baseURLString: AssistSettings.baseURLString)?.host() == "api.openai.com",
              let key = AssistKeychain.read(for: .openAICompatible), !key.isEmpty,
              key != apiKey else { return nil }
        return key
    }

    // MARK: - system voices

    @ViewBuilder
    private var systemSection: some View {
        OrbitSettingsSection(title: "System voices") {
            OrbitSettingsRow(title: "Voice") {
                Picker("Voice", selection: $systemVoiceIdentifier) {
                    Text("Best available (matches the page)").tag(String?.none)
                    ForEach(systemVoices) { voice in
                        Self.row(for: voice).tag(String?.some(voice.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: SettingsMetrics.fieldColumnWidth)
            }
            .onChange(of: systemVoiceIdentifier) { _, newValue in ReaderSettings.speechVoiceIdentifier = newValue }

            systemVoiceFootnote
        }
    }

    private static var systemLanguage: String? { Locale.current.language.languageCode?.identifier }

    // the saved voice stays selectable even when it is not one of this language's voices.
    private static func systemVoiceOptions() -> [ReadAloudVoiceOption] {
        var options = ReadAloudController.availableVoices(for: systemLanguage)
        if let stored = ReaderSettings.speechVoiceIdentifier, !options.contains(where: { $0.id == stored }),
           let voice = AVSpeechSynthesisVoice(identifier: stored) {
            options.append(ReadAloudVoiceOption(id: stored, name: voice.name, language: voice.language, qualityLabel: "Standard"))
        }
        return options
    }

    private static func row(for voice: ReadAloudVoiceOption) -> Text {
        guard voice.qualityLabel != "Standard" else { return Text(voice.name) }
        return Text("\(voice.name)  \(Text(voice.qualityLabel).foregroundStyle(.secondary))")
    }

    // a saved voice that has since been removed reads as the best available voice, as it behaves.
    private static func installedVoiceIdentifier() -> String? {
        guard let stored = ReaderSettings.speechVoiceIdentifier, AVSpeechSynthesisVoice(identifier: stored) != nil else { return nil }
        return stored
    }

    private var systemVoiceFootnote: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !hasHighQualityVoice {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text("Premium and Enhanced voices sound the most natural. Download them in System Settings > Accessibility > Spoken Content > System Voice > Manage Voices. If you use a Siri voice for Spoken Content, Read Aloud uses it while VoiceOver is on.")
                    .font(.system(size: 11, weight: hasHighQualityVoice ? .regular : .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            OrbitButton(title: "Open Spoken Content Settings", kind: .secondary, isCompact: true) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
    }
}
