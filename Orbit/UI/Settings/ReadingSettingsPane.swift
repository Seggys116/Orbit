import SwiftUI

struct ReadingSettingsPane: View {
    @State private var smartTemplates = ReaderSettings.usesSmartTemplates
    @State private var describeImages = ReaderSettings.describesImages
    @State private var filterNoise = ReaderSettings.filtersNoise
    @State private var opensWithVoiceOver = ReaderSettings.opensWithVoiceOver
    @State private var refinesDarkMode = ReaderSettings.refinesDarkModeWithIntelligence
    @State private var speechRate = ReadingSettingsPane.nearestListedRate()
    @State private var darkModeHosts = SiteDarkModeStore.allEnabledHosts()
    @State private var hasRefinements = !SiteDarkModeStore.allFixupHosts().isEmpty

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionStackSpacing) {
            Text("Reading").font(.system(size: 20, weight: .bold))

            OrbitSettingsSection(title: "Reader") {
                switchRow(
                    "Smart templates",
                    "Shows recipes, guides, reviews and similar pages in a layout made for them.",
                    $smartTemplates
                )
                .onChange(of: smartTemplates) { _, newValue in ReaderSettings.usesSmartTemplates = newValue }

                switchRow(
                    "Describe images",
                    "Writes a description on this Mac for images the page left without one.",
                    $describeImages
                )
                .onChange(of: describeImages) { _, newValue in ReaderSettings.describesImages = newValue }

                switchRow(
                    "Filter spam and filler",
                    "Leaves out newsletter prompts, share bars and similar.",
                    $filterNoise
                )
                .onChange(of: filterNoise) { _, newValue in ReaderSettings.filtersNoise = newValue }

                switchRow(
                    "Open Reader with VoiceOver",
                    "Opens articles, recipes, guides, reviews and documentation in Reader when VoiceOver is on.",
                    $opensWithVoiceOver
                )
                .onChange(of: opensWithVoiceOver) { _, newValue in ReaderSettings.opensWithVoiceOver = newValue }
            }

            OrbitSettingsSection(title: "Read Aloud") {
                OrbitSettingsRow(title: "Speed") {
                    Picker("Speed", selection: $speechRate) {
                        ForEach(ReaderSession.speechRates, id: \.self) { rate in
                            Text("\(String(format: "%g", rate))x").tag(rate)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 100)
                }
                .onChange(of: speechRate) { _, newValue in ReaderSettings.speechRate = newValue }

                OrbitSettingsActionRow {
                    Text("Choose the engine and voice in Voices.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } trailing: {
                    OrbitButton(title: "Voice settings…", kind: .secondary, isCompact: true) {
                        SettingsWindowController.show(pane: .voices)
                    }
                }
            }

            OrbitSettingsSection(title: "Apple Intelligence") {
                appleIntelligenceRow
            }

            OrbitSettingsSection(title: "Dark Mode") {
                switchRow(
                    "Refine with Apple Intelligence",
                    "Corrects logos, brand colours and diagrams once for each Dark Mode site.",
                    $refinesDarkMode
                )
                .onChange(of: refinesDarkMode) { _, newValue in ReaderSettings.refinesDarkModeWithIntelligence = newValue }

                if darkModeHosts.isEmpty {
                    Text("No sites use Dark Mode. Turn it on from a site's controls.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                } else {
                    ForEach(darkModeHosts, id: \.self) { host in
                        OrbitSettingsActionRow {
                            Text(host)
                                .font(.system(size: OrbitControlMetrics.settingsRowTitleFontSize))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } trailing: {
                            OrbitButton(title: "Remove", kind: .secondary, isCompact: true) {
                                SiteDarkModeStore.setEnabled(false, forHost: host)
                            }
                            .accessibilityLabel("Remove Dark Mode for \(host)")
                        }
                    }
                }

                OrbitSettingsActionRow {
                    OrbitButton(title: "Reset Dark Mode refinements", kind: .secondary) {
                        SiteDarkModeStore.clearAllFixups()
                    }
                    .disabled(!hasRefinements)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SiteDarkModeStore.didChangeNotification)) { _ in
            darkModeHosts = SiteDarkModeStore.allEnabledHosts()
            hasRefinements = !SiteDarkModeStore.allFixupHosts().isEmpty
        }
    }

    private func switchRow(_ title: String, _ description: String, _ isOn: Binding<Bool>) -> some View {
        OrbitSettingsRow(title: title, description: description) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    @ViewBuilder
    private var appleIntelligenceRow: some View {
        switch PageIntelligence.onDeviceStatus {
        case .available:
            OrbitSettingsValueRow(title: "Status") {
                Text("Available").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .unavailable(let reason):
            OrbitSettingsValueRow(title: "Status", description: reason) {
                Text("Unavailable").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private static func nearestListedRate() -> Double {
        let stored = ReaderSettings.speechRate
        return ReaderSession.speechRates.min { abs($0 - stored) < abs($1 - stored) } ?? 1
    }
}
