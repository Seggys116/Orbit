import SwiftUI
import UIKit
import WebKit

struct ProfilesSettingsView: View {
    @Environment(MobileBrowser.self) private var browser
    @State private var isNamingNewProfile = false
    @State private var newProfileName = ""
    @State private var createdProfileID: ProfileID?

    var body: some View {
        let profiles = ProfileListing.listed(in: browser.store)
        List {
            Section {
                ForEach(profiles) { profile in
                    NavigationLink {
                        ProfileSettingsDetailView(profileID: profile.id)
                    } label: {
                        ProfileSettingsRow(
                            profile: profile,
                            spaceCount: browser.store.spaces.filter { $0.profileID == profile.id }.count
                        )
                    }
                }
            } footer: {
                Text("Profiles keep logins, cookies, website data and search settings separate between Spaces.")
            }
        }
        .navigationTitle("Profiles")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Profile", systemImage: "plus") {
                    newProfileName = ""
                    isNamingNewProfile = true
                }
            }
        }
        .alert("New Profile", isPresented: $isNamingNewProfile) {
            TextField("Name", text: $newProfileName)
                .textInputAutocapitalization(.words)
            Button("Create", action: createProfile)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A new profile starts signed out of every website.")
        }
        .navigationDestination(item: $createdProfileID) { id in
            ProfileSettingsDetailView(profileID: id)
        }
    }

    private func createProfile() {
        let trimmed = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        createdProfileID = browser.store.createProfile(name: trimmed.isEmpty ? "New Profile" : trimmed)
    }
}

enum ProfileListing {
    // profiles that keep no data are private ones; the mac's profile settings leave them out as well
    static func listed(in store: BrowserStore) -> [Profile] {
        store.profiles.filter(\.isPersistent)
    }

    // two profiles can share a name, so the settings that list them say which spaces each one covers
    static func spaceNames(for profile: Profile, in store: BrowserStore) -> String {
        let names = store.spaces.filter { $0.profileID == profile.id }.map(\.name)
        return names.isEmpty ? "Not used by any Space" : names.formatted(.list(type: .and))
    }
}

private struct ProfileSettingsRow: View {
    var profile: Profile
    var spaceCount: Int

    var body: some View {
        HStack(spacing: 12) {
            ProfileBadge(profile: profile)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .lineLimit(2)
                Text(spaceCount == 1 ? "1 Space" : "\(spaceCount) Spaces")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct ProfileBadge: View {
    var profile: Profile

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    var body: some View {
        Image(systemName: profile.symbolName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(profile.tint.opaque.color, in: .rect(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Detail

struct ProfileSettingsDetailView: View {
    let profileID: ProfileID

    @Environment(MobileBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @State private var draftName = ""
    @State private var confirmingClearData = false
    @State private var confirmingDeletion = false
    @State private var isClearingData = false
    @State private var clearOutcome: String?
    @FocusState private var nameFieldFocused: Bool

    @ScaledMetric(relativeTo: .body) private var swatchSize: CGFloat = 28

    private var profile: Profile? { browser.store.profile(profileID) }

    var body: some View {
        Group {
            if let profile {
                form(for: profile)
            } else {
                ContentUnavailableView(
                    "Profile Deleted",
                    systemImage: "person.crop.circle.badge.xmark",
                    description: Text("This profile was deleted, possibly on another device.")
                )
            }
        }
        .navigationTitle(profile?.name ?? "Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draftName = profile?.name ?? "" }
        .onDisappear(perform: commitName)
    }

    private func form(for profile: Profile) -> some View {
        let spaces = browser.store.spaces.filter { $0.profileID == profileID }
        let listedCount = ProfileListing.listed(in: browser.store).count
        let deletionBlocked = !spaces.isEmpty || listedCount <= 1
        return Form {
            Section {
                TextField("Name", text: $draftName)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($nameFieldFocused)
                    .onSubmit(commitName)
                NavigationLink {
                    SymbolGridPicker(selection: profile.symbolName) { symbol in
                        browser.store.setProfileSymbol(symbol, forProfile: profileID)
                    }
                    .navigationTitle("Symbol")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent("Symbol") {
                        Image(systemName: profile.symbolName)
                            .accessibilityLabel(profile.symbolName.replacingOccurrences(of: ".", with: " "))
                    }
                }
                ColorPicker("Color", selection: tintBinding, supportsOpacity: false)
            } header: {
                Text("Name and Look")
            }

            Section {
                Picker("Search Engine", selection: profileBinding(\.searchEngine)) {
                    ForEach(SearchEngine.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                Toggle("Search Suggestions", isOn: profileBinding(\.includesSearchSuggestions))
            } header: {
                Text("Search")
            } footer: {
                Text("Suggestions send what you type in the address bar to the search engine as you type.")
            }

            Section {
                Picker("Archive Today Tabs", selection: archivePolicyBinding) {
                    ForEach(ArchivePolicy.allCases, id: \.self) { policy in
                        Text(policy.menuTitle).tag(policy)
                    }
                }
            } header: {
                Text("Tabs")
            } footer: {
                Text("Today tabs in this profile's Spaces move to the Archive once they have gone unused this long.")
            }

            if !spaces.isEmpty {
                Section("Spaces") {
                    ForEach(spaces) { space in
                        Label {
                            Text(space.name)
                        } icon: {
                            SpaceSwatch(space: space, size: swatchSize)
                        }
                    }
                }
            }

            if browser.pages.persistentWebsiteData {
                Section {
                    Button(role: .destructive) {
                        confirmingClearData = true
                    } label: {
                        HStack {
                            Label("Clear Website Data", systemImage: "trash")
                            Spacer()
                            if isClearingData { ProgressView() }
                        }
                    }
                    .disabled(isClearingData)
                } footer: {
                    if let clearOutcome {
                        Text(clearOutcome)
                    } else {
                        Text("Removes cookies, caches and site storage on this \(UIDevice.current.model), which signs you out of websites in this profile.")
                    }
                }
            }

            Section {
                Button("Delete Profile", systemImage: "person.crop.circle.badge.minus", role: .destructive) {
                    confirmingDeletion = true
                }
                .disabled(deletionBlocked)
            } footer: {
                if listedCount <= 1 {
                    Text("Orbit needs at least one profile, so the last one can't be deleted.")
                } else if !spaces.isEmpty {
                    Text("Move every Space to another profile before deleting this one.")
                }
            }
        }
        .onChange(of: nameFieldFocused) { _, focused in
            if !focused { commitName() }
        }
        .onChange(of: profile.name) { _, newName in
            if !nameFieldFocused { draftName = newName }
        }
        .confirmationDialog(
            "Clear website data for \u{201C}\(profile.name)\u{201D}?",
            isPresented: $confirmingClearData,
            titleVisibility: .visible
        ) {
            Button("Clear Website Data", role: .destructive) { clearWebsiteData(named: profile.name) }
        } message: {
            Text("You will be signed out of websites in this profile.")
        }
        .confirmationDialog(
            "Delete \u{201C}\(profile.name)\u{201D}?",
            isPresented: $confirmingDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Profile", role: .destructive, action: delete)
        } message: {
            Text("The profile and its search and archive settings are removed. Website data it kept on this device is not cleared.")
        }
    }

    // MARK: - Bindings

    private func profileBinding<Value: Equatable>(_ keyPath: WritableKeyPath<Profile, Value>) -> Binding<Value> {
        Binding(
            get: { (browser.store.profile(profileID) ?? Profile(name: ""))[keyPath: keyPath] },
            set: { newValue in updateProfile { $0[keyPath: keyPath] = newValue } }
        )
    }

    private var archivePolicyBinding: Binding<ArchivePolicy> {
        Binding(
            get: { browser.store.profile(profileID)?.archivePolicy ?? .after12Hours },
            set: { browser.store.setArchivePolicy($0, forProfile: profileID) }
        )
    }

    private var tintBinding: Binding<Color> {
        Binding(
            get: { (browser.store.profile(profileID)?.tint ?? ThemeColor(red: 0.45, green: 0.42, blue: 0.95)).color },
            set: { newColor in
                let converted = ThemeColor(UIColor(newColor))
                func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }
                let tint = ThemeColor(red: clamp(converted.red), green: clamp(converted.green), blue: clamp(converted.blue))
                guard browser.store.profile(profileID)?.tint != tint else { return }
                browser.store.setProfileTint(tint, forProfile: profileID)
            }
        )
    }

    // the store has no setter for a profile's search engine or suggestions; this is the same single state write MobileSettingsView's search page makes
    private func updateProfile(_ change: (inout Profile) -> Void) {
        let store = browser.store
        guard let index = store.state.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var newState = store.state
        change(&newState.profiles[index])
        guard newState.profiles[index] != store.state.profiles[index] else { return }
        store.state = newState
    }

    // MARK: - Actions

    private func commitName() {
        guard let current = browser.store.profile(profileID) else { return }
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftName = current.name
            return
        }
        guard trimmed != current.name else { return }
        browser.store.renameProfile(profileID, to: trimmed)
    }

    private func clearWebsiteData(named name: String) {
        isClearingData = true
        clearOutcome = nil
        let dataStore = WKWebsiteDataStore(forIdentifier: profileID)
        CertificateExceptionStore.shared.removeAll(profile: profileID.uuidString)
        Task {
            await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            isClearingData = false
            clearOutcome = "Website data for \(name) cleared."
        }
    }

    private func delete() {
        guard browser.store.deleteProfile(profileID) else { return }
        CertificateExceptionStore.shared.removeAll(profile: profileID.uuidString)
        dismiss()
    }
}
