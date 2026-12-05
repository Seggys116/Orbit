import SwiftUI

// every boost, by site, with the switch that turns Boosts off everywhere, as the mac's library lists them.
struct BoostsSettingsView: View {
    @Environment(MobileBrowser.self) private var browser
    @State private var isGloballyEnabled = BoostsGlobalSettings.isEnabled

    private var store: BoostStore { browser.services.boostStore }

    private var sites: [(host: String, boosts: [Boost])] {
        Dictionary(grouping: store.boosts, by: \.host)
            .map { (host: $0.key, boosts: $0.value.sorted { $0.createdAt < $1.createdAt }) }
            .sorted { $0.host.localizedStandardCompare($1.host) == .orderedAscending }
    }

    var body: some View {
        Form {
            Section {
                Toggle(BoostsGlobalSettings.label, isOn: Binding(
                    get: { isGloballyEnabled },
                    set: { value in
                        isGloballyEnabled = value
                        BoostsGlobalSettings.isEnabled = value
                        MobileBoostRuntime.shared.boostsDidChange()
                    }
                ))
            } footer: {
                Text("Make a Boost from a page's actions. Boosts sync with Orbit on your other devices.")
            }
            if sites.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Boosts",
                        systemImage: "paintbrush.pointed",
                        description: Text("Open a site, then choose Boost This Site from its page actions.")
                    )
                }
            }
            ForEach(sites, id: \.host) { site in
                Section(site.host) {
                    ForEach(site.boosts) { boost in
                        NavigationLink {
                            BoostSettingsDetail(boostID: boost.id)
                        } label: {
                            BoostRow(boost: boost)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { store.deleteBoost(site.boosts[index].id) }
                    }
                }
            }
        }
        .navigationTitle("Boosts")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { isGloballyEnabled = BoostsGlobalSettings.isEnabled }
    }
}

private struct BoostRow: View {
    @Environment(MobileBrowser.self) private var browser
    var boost: Boost

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(boost.isEnabled ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(boost.name).lineLimit(1)
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Toggle("On", isOn: Binding(
                get: { boost.isEnabled },
                set: { browser.services.boostStore.setEnabled($0, forBoost: boost.id) }
            ))
            .labelsHidden()
        }
    }

    private var summary: String {
        var parts: [String] = []
        if !boost.hasDefaultVisualAdjustments { parts.append("Colors") }
        if boost.fontFamily != nil { parts.append("Font") }
        if boost.pageSizeScale != 1 { parts.append("\(Int((boost.pageSizeScale * 100).rounded()))%") }
        if !boost.zappedSelectors.isEmpty { parts.append("\(boost.zappedSelectors.count) zapped") }
        if !boost.customCSS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("CSS") }
        if !boost.customJavaScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("JavaScript") }
        return parts.isEmpty ? (boost.isEnabled ? "On" : "Off") : parts.joined(separator: " · ")
    }
}

private struct BoostSettingsDetail: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    var boostID: UUID
    @State private var zap = BoostZapSession()

    var body: some View {
        Form {
            BoostEditorForm(boostID: boostID, zapTab: nil, zap: zap, onDeleted: { dismiss() })
        }
        .navigationTitle(browser.services.boostStore.boost(boostID)?.host ?? "Boost")
        .navigationBarTitleDisplayMode(.inline)
    }
}
