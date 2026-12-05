import SwiftUI

struct PageFitSettingsView: View {
    @Bindable private var settings = PageFitSettings.shared

    var body: some View {
        let intelligence = PageFitIntelligence.status
        Section {
            Toggle("Fit Pages to This Screen", isOn: $settings.isEnabled)
            Toggle("Use Apple Intelligence", isOn: $settings.usesAppleIntelligence)
                .disabled(!settings.isEnabled || intelligence != .available)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Layout fixes are computed on this device and the page's text is never sent anywhere.")
                if case .unavailable(let reason) = intelligence {
                    Text(reason)
                }
            }
        }

        if !settings.originalHosts.isEmpty {
            Section("Shown as Original") {
                ForEach(settings.sortedOriginalHosts, id: \.self) { host in
                    Text(host)
                }
                .onDelete { offsets in
                    let hosts = settings.sortedOriginalHosts
                    for offset in offsets {
                        settings.setShowsOriginal(false, host: hosts[offset])
                    }
                }
            }
        }
    }
}
