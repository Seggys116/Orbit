import SwiftUI

struct ReadingSettingsView: View {
    @AppStorage(ReaderSettings.smartTemplatesKey, store: OrbitDefaults.standard) private var smartTemplates = true
    @AppStorage(ReaderSettings.describeImagesKey, store: OrbitDefaults.standard) private var describeImages = true
    @AppStorage(ReaderSettings.filterNoiseKey, store: OrbitDefaults.standard) private var filterNoise = true
    @AppStorage(ReaderSettings.openWithVoiceOverKey, store: OrbitDefaults.standard) private var opensWithVoiceOver = false
    @AppStorage(ReaderSettings.darkModeIntelligenceKey, store: OrbitDefaults.standard) private var refinesDarkMode = true
    @AppStorage(ReaderSettings.speechRateKey, store: OrbitDefaults.standard) private var speechRate = 1.0

    @State private var sites = SiteDarkModeStore.allEnabledHosts()
    @State private var confirmingReset = false

    var body: some View {
        let status = PageIntelligence.onDeviceStatus
        Form {
            Section {
                Toggle("Smart Templates", isOn: $smartTemplates)
                Toggle("Describe Images", isOn: $describeImages)
                Toggle("Filter Spam and Filler", isOn: $filterNoise)
                Toggle("Open Reader with VoiceOver", isOn: $opensWithVoiceOver)
            } header: {
                Text("Reader")
            } footer: {
                Text("Smart templates lay out recipes, guides and reviews from the page. Image descriptions are written on this device for pictures that have no alt text. With VoiceOver on, articles, recipes, guides, reviews and documentation open in the reader.")
            }

            Section {
                Stepper(value: $speechRate, in: ReaderSettings.minimumSpeechRate...ReaderSettings.maximumSpeechRate, step: 0.25) {
                    LabeledContent("Speed", value: ReaderCenter.speedText(speechRate))
                }
                NavigationLink(value: SettingsRoute.voices) {
                    Text("Voices")
                }
            } header: {
                Text("Read Aloud")
            } footer: {
                Text("Choose the engine and voice Read Aloud speaks with under Voices.")
            }

            Section {
                Toggle("Refine with Apple Intelligence", isOn: $refinesDarkMode)
                    .disabled(!status.isAvailable)
                if sites.isEmpty {
                    Text("No sites yet. Turn on Dark Mode from a page's menu.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sites, id: \.self) { Text($0) }
                        .onDelete(perform: removeSites)
                }
                Button("Reset Refinements", role: .destructive) { confirmingReset = true }
            } header: {
                Text("Dark Mode")
            } footer: {
                Text("Apple Intelligence checks a site once after Dark Mode turns on and corrects logos, brand colors and diagrams that look wrong. Resetting makes Orbit check again on the next visit.")
            }

            Section {
                LabeledContent("Status", value: status.isAvailable ? "Available" : "Unavailable")
                if case .unavailable(let reason) = status {
                    Text(reason).foregroundStyle(.secondary)
                }
            } header: {
                Text("Apple Intelligence")
            } footer: {
                Text("Templates for pages without schema.org data, spam filtering, image descriptions and Dark Mode refinements run on this device.")
            }
        }
        .navigationTitle("Reading")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: SiteDarkModeStore.didChangeNotification)) { _ in
            sites = SiteDarkModeStore.allEnabledHosts()
        }
        .confirmationDialog("Reset refinements for all Dark Mode sites?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset Refinements", role: .destructive) {
                SiteDarkModeStore.clearAllFixups()
            }
        }
    }

    private func removeSites(at offsets: IndexSet) {
        for index in offsets where sites.indices.contains(index) {
            SiteDarkModeStore.setEnabled(false, forHost: sites[index])
        }
    }
}
