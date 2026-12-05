import SwiftUI

// the ios counterpart of the mac's ad blocker pane: the same switch, lists and update button, plus the sites it leaves alone.
struct AdBlockerSettingsView: View {
    @Environment(MobileBrowser.self) private var browser

    var body: some View {
        AdBlockerForm(controller: browser.services.contentBlocking.controller)
    }
}

private struct AdBlockerForm: View {
    @ObservedObject var controller: ContentBlockingController
    @State private var newSite = ""
    @FocusState private var isAddingSite: Bool

    var body: some View {
        Form {
            Section {
                Toggle("Block Ads & Trackers", isOn: Binding(
                    get: { controller.isEnabled },
                    set: { value in Task { await controller.setEnabled(value) } }
                ))
                Button {
                    Task { await controller.refresh(force: true) }
                } label: {
                    HStack {
                        Text(controller.isUpdating ? "Updating…" : "Update Lists Now")
                        Spacer()
                        if controller.isUpdating { ProgressView() }
                    }
                }
                .disabled(controller.isUpdating)
            } footer: {
                Text(summaryText)
            }

            ForEach(FilterListCategory.allCases, id: \.self) { category in
                categorySection(category)
            }

            allowedSitesSection
        }
        .navigationTitle("Ad Blocker")
        .navigationBarTitleDisplayMode(.inline)
        .task { await controller.awaitInitialCacheLoad() }
    }

    private var summaryText: String {
        if controller.isUpdating { return "Downloading and compiling filter lists…" }
        let listCount = controller.enabledListIDs.count
        var text = "\(controller.compiledRuleCount.formatted()) rules compiled from \(listCount) enabled list\(listCount == 1 ? "" : "s")."
        if let lastUpdatedAt = controller.lastUpdatedAt {
            text += " Last updated \(Self.relative(lastUpdatedAt))."
        } else {
            text += " Never updated."
        }
        return text
    }

    @ViewBuilder
    private func categorySection(_ category: FilterListCategory) -> some View {
        let lists = FilterListCatalog.lists(in: category).sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        if !lists.isEmpty {
            Section {
                if let masterTitle = category.settingsRowTitle {
                    Toggle(masterTitle, isOn: Binding(
                        get: { controller.isCategoryEnabled(category) },
                        set: { value in Task { await controller.setCategory(category, enabled: value) } }
                    ))
                }
                ForEach(lists) { descriptor in
                    FilterListRow(
                        descriptor: descriptor,
                        isEnabled: controller.enabledListIDs.contains(descriptor.id),
                        statusText: statusText(for: descriptor),
                        isFailed: isFailed(descriptor.id),
                        onToggle: { value in Task { await controller.setList(descriptor.id, enabled: value) } }
                    )
                }
            } header: {
                Text(category.displayName)
            } footer: {
                if let footnote = category.settingsRowFootnote { Text(footnote) }
            }
        }
    }

    private func isFailed(_ listID: String) -> Bool {
        if case .failed = controller.listStates[listID] { return true }
        return false
    }

    private func statusText(for descriptor: FilterListDescriptor) -> String {
        let isEnabled = controller.enabledListIDs.contains(descriptor.id)
        var parts: [String] = []
        switch controller.listStates[descriptor.id] {
        case .cached(let entry)?, .stale(let entry)?:
            parts.append("Updated \(Self.relative(entry.fetchedAt))")
        case .failed(let message, _)?:
            parts.append("Update failed: \(message)")
        case .neverFetched?, nil:
            parts.append("Not yet downloaded")
        }
        if isEnabled, let stats = controller.listCompileStats[descriptor.id] {
            parts.append("\(stats.totalCompiledRules.formatted()) rules compiled")
        } else if !isEnabled {
            parts.append("Off")
        }
        return parts.joined(separator: " · ")
    }

    private static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    // MARK: allowed sites

    private var allowedSites: [String] {
        controller.allowlistedHosts.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var allowedSitesSection: some View {
        Section {
            ForEach(allowedSites, id: \.self) { host in
                Text(host)
            }
            .onDelete { offsets in
                let hosts = allowedSites
                for index in offsets {
                    guard let url = AllowedSite.url(from: hosts[index]) else { continue }
                    Task { await controller.setAllowlisted(false, for: url) }
                }
            }
            HStack {
                TextField("Add a site", text: $newSite)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .focused($isAddingSite)
                    .onSubmit(addSite)
                Button("Add", action: addSite)
                    .disabled(AllowedSite.url(from: newSite) == nil)
            }
        } header: {
            Text("Allowed Sites")
        } footer: {
            Text("Ads and trackers are not blocked on these sites or their subdomains.")
        }
    }

    private func addSite() {
        guard let url = AllowedSite.url(from: newSite) else { return }
        newSite = ""
        isAddingSite = false
        Task { await controller.setAllowlisted(true, for: url) }
    }
}

private struct FilterListRow: View {
    var descriptor: FilterListDescriptor
    var isEnabled: Bool
    var statusText: String
    var isFailed: Bool
    var onToggle: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(descriptor.displayName)
                    if descriptor.isDefaultEnabled {
                        Text("Default")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.tertiary.opacity(0.3)))
                    }
                }
                Text("\(statusText) · \(descriptor.licence)")
                    .font(.footnote)
                    .foregroundStyle(isFailed ? Color.red : .secondary)
                if let link = descriptor.infoURL ?? descriptor.licenceURL {
                    Link("Info", destination: link)
                        .font(.footnote)
                        .buttonStyle(.borderless)
                }
            }
            Spacer(minLength: 0)
            Toggle(descriptor.displayName, isOn: Binding(get: { isEnabled }, set: onToggle))
                .labelsHidden()
        }
    }
}
