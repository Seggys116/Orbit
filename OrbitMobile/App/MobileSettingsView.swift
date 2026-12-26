import CloudKit
import OSLog
import SwiftUI
import UIKit
import WebKit

struct MobileSettingsView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.screenGeometry) private var screen
    @State private var path = NavigationPath()
    @AppStorage(MobileFloatingVideo.settingsKey, store: OrbitDefaults.standard) private var floatVideo = true

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                SettingsManagementLinks()
                if let sync = browser.sync {
                    ICloudSettingsSection(sync: sync)
                }
                Section {
                    NavigationLink {
                        Form { PageFitSettingsView() }
                            .navigationTitle("Fit Pages to This Screen")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("Fit Pages to This Screen", systemImage: "rectangle.portrait.arrowtriangle.2.inward")
                    }
                    Toggle("Float video when leaving a tab", isOn: $floatVideo)
                    NavigationLink {
                        ReadingSettingsView()
                    } label: {
                        Label("Reading", systemImage: "book")
                    }
                    NavigationLink(value: SettingsRoute.voices) {
                        Label("Voices", systemImage: "waveform")
                    }
                    if CameraControlSettings.shared.isSupported {
                        NavigationLink {
                            CameraControlSettingsView()
                        } label: {
                            Label("Camera Control", systemImage: "button.horizontal.top.press")
                        }
                    }
                    NavigationLink {
                        SearchSettingsPage()
                    } label: {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    NavigationLink {
                        PrivacySettingsPage()
                    } label: {
                        Label("Privacy", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        AdBlockerSettingsView()
                    } label: {
                        Label("Ad Blocker", systemImage: "shield.lefthalf.filled")
                    }
                    NavigationLink {
                        PasswordsSettingsView()
                    } label: {
                        Label("Passwords", systemImage: "key")
                    }
                }
                if screen.railEdge != .none {
                    OuterScreenSection()
                }
                TemporarySpaceSection()
                DefaultBrowserSection()
                AboutSection()
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .voices: VoicesSettingsView()
                }
            }
            .onChange(of: browser.settingsRoute, initial: true) { _, route in
                guard let route else { return }
                browser.settingsRoute = nil
                path.append(route)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Outer Screen

private struct OuterScreenSection: View {
    @Bindable private var settings = OuterScreenSettings.shared

    var body: some View {
        Section {
            Picker(selection: $settings.layout) {
                ForEach(OuterScreenLayout.allCases) { layout in
                    Text(layout.title).tag(layout)
                }
            } label: {
                Label("Outer Screen", systemImage: "iphone")
            }
        } footer: {
            Text(settings.layout == .likeIPhone
                ? "The page fills the screen with the address bar at the bottom, and pages are fitted around the camera."
                : "The page sits beside a column of controls along the camera's edge.")
        }
    }
}

// MARK: - iCloud

private struct ICloudSettingsSection: View {
    let sync: CloudSyncEngine
    @State private var account: AccountState = .checking
    @State private var isSyncingNow = false

    enum AccountState: Equatable {
        case checking
        case status(CKAccountStatus)
        case notConfigured
        case failed(String)
    }

    var body: some View {
        Section {
            Toggle("Sync with iCloud", isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) }))
            LabeledContent("Status") {
                Text(statusText)
                    .foregroundStyle(isError ? Color.red : Color.secondary)
            }
            LabeledContent("Last Synced") {
                if let date = sync.lastSyncedAt {
                    Text(date, format: .relative(presentation: .named))
                } else {
                    Text("Never")
                }
            }
            LabeledContent("iCloud Account", value: accountText)
            Button {
                syncNow()
            } label: {
                HStack {
                    Text("Sync Now")
                    Spacer()
                    if isSyncingNow || sync.status.isActivelyWorking {
                        ProgressView()
                    }
                }
            }
            .disabled(!canSyncNow)
            if needsSettingsApp {
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
            }
        } header: {
            Text("iCloud")
        } footer: {
            Text(footerText)
        }
        .task { await refreshAccount() }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            Task { await refreshAccount() }
        }
    }

    private var device: String { UIDevice.current.model }

    private var isError: Bool {
        if case .error = sync.status { return true }
        return false
    }

    private var statusText: String {
        switch sync.status {
        case .disabled:
            return "Not running"
        case .off:
            return "Off"
        case .unavailable(let reason):
            switch reason {
            case .noAccount: return "Not signed in"
            case .restricted: return "Restricted"
            case .couldNotDetermine: return "Can't reach iCloud"
            case .temporarilyUnavailable: return "Temporarily unavailable"
            case .containerNotConfigured: return "Not set up in this build"
            }
        case .idle(let lastSyncedAt):
            return lastSyncedAt == nil ? "Waiting for the first sync" : "Up to date"
        case .syncing:
            return "Syncing"
        case .error:
            return "Couldn't sync"
        }
    }

    private var accountText: String {
        switch account {
        case .checking: return "Checking"
        case .notConfigured: return "Not available in this build"
        case .failed: return "Couldn't check"
        case .status(let status):
            switch status {
            case .available: return "Signed in"
            case .noAccount: return "Not signed in"
            case .restricted: return "Restricted"
            case .temporarilyUnavailable: return "Needs attention"
            case .couldNotDetermine: return "Couldn't check"
            @unknown default: return "Couldn't check"
            }
        }
    }

    private var needsSettingsApp: Bool {
        switch account {
        case .status(.noAccount), .status(.temporarilyUnavailable): return true
        default: return false
        }
    }

    private var canSyncNow: Bool {
        guard sync.isEnabled, sync.isStarted, !isSyncingNow, !sync.isRecovering else { return false }
        if case .unavailable(.containerNotConfigured) = sync.status { return false }
        return true
    }

    private var footerText: String {
        switch account {
        case .status(.noAccount):
            return "This \(device) isn't signed in to iCloud. Open Settings, sign in with your Apple Account, and make sure iCloud is on. Orbit keeps everything on this \(device) until then."
        case .status(.restricted):
            return "iCloud is restricted on this \(device), usually by Screen Time or a device management profile. Orbit keeps everything on this \(device)."
        case .status(.temporarilyUnavailable):
            return "Your Apple Account needs attention before iCloud can be used. Open Settings and check the banner under your name."
        case .notConfigured:
            return "This build of Orbit isn't signed for Orbit's iCloud container, so it can't sync. Everything is saved on this \(device)."
        case .failed(let message):
            return "Orbit couldn't check your iCloud account: \(message)"
        case .checking, .status:
            break
        }
        if case .error = sync.status, let problem = sync.lastProblem {
            return "\(problem.message) \(problem.recoveryHint)"
        }
        if case .error(let message) = sync.status {
            return message
        }
        if !sync.isEnabled {
            return "Sync is off. Everything is saved on this \(device) only."
        }
        return "Spaces, Favorites, Pinned and Today tabs sync with Orbit on your Mac and other devices through your private iCloud database. Search engines and website data stay on each device."
    }

    private func syncNow() {
        isSyncingNow = true
        Task {
            await sync.refreshNow()
            await refreshAccount()
            isSyncingNow = false
        }
    }

    private func refreshAccount() async {
        // CKContainer(identifier:) raises rather than throws for a container this build isn't entitled to
        guard SyncEntitlements.availability(forContainer: CloudSyncEngine.containerIdentifier).isReady else {
            account = .notConfigured
            return
        }
        do {
            let status = try await CKContainer(identifier: CloudSyncEngine.containerIdentifier).accountStatus()
            account = .status(status)
        } catch {
            account = .failed(error.localizedDescription)
        }
    }
}

// MARK: - Search

private struct SearchSettingsPage: View {
    @Environment(MobileBrowser.self) private var browser

    var body: some View {
        let profiles = ProfileListing.listed(in: browser.store)
        Form {
            ForEach(profiles) { profile in
                Section {
                    Picker("Search Engine", selection: engineBinding(for: profile.id)) {
                        ForEach(SearchEngine.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    Toggle("Search Suggestions", isOn: suggestionsBinding(for: profile.id))
                } header: {
                    if profiles.count > 1 {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(profile.name, systemImage: profile.symbolName)
                            Text(ProfileListing.spaceNames(for: profile, in: browser.store)).font(.footnote)
                        }
                    }
                } footer: {
                    if profile.id == profiles.last?.id {
                        Text("Suggestions send what you type in the address bar to the search engine as you type. Each profile keeps its own choice on this device.")
                    }
                }
            }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func engineBinding(for id: ProfileID) -> Binding<SearchEngine> {
        Binding(
            get: { browser.store.profile(id)?.searchEngine ?? .fallback },
            set: { engine in browser.store.updateProfile(id) { $0.searchEngine = engine } }
        )
    }

    private func suggestionsBinding(for id: ProfileID) -> Binding<Bool> {
        Binding(
            get: { browser.store.profile(id)?.includesSearchSuggestions ?? true },
            set: { enabled in browser.store.updateProfile(id) { $0.includesSearchSuggestions = enabled } }
        )
    }
}

private extension BrowserStore {
    func updateProfile(_ id: ProfileID, _ change: (inout Profile) -> Void) {
        guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { return }
        var newState = state
        change(&newState.profiles[index])
        guard newState.profiles[index] != state.profiles[index] else { return }
        state = newState
    }
}

// MARK: - Privacy

private struct PrivacySettingsPage: View {
    @Environment(MobileBrowser.self) private var browser
    @State private var confirmingHistory = false
    @State private var profileToClear: Profile?
    @State private var outcome: String?

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "MobileSettings")

    var body: some View {
        Form {
            Section {
                Button("Clear History", role: .destructive) { confirmingHistory = true }
                    .disabled(browser.history == nil)
            } footer: {
                Text("Removes every page Orbit has recorded on this \(UIDevice.current.model) for all profiles. History is not synced.")
            }
            if browser.pages.persistentWebsiteData {
                Section {
                    let profiles = ProfileListing.listed(in: browser.store)
                    ForEach(profiles) { profile in
                        Button(role: .destructive) {
                            profileToClear = profile
                        } label: {
                            if profiles.count > 1 {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Clear Website Data for \(profile.name)")
                                    Text(ProfileListing.spaceNames(for: profile, in: browser.store))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Clear Website Data")
                            }
                        }
                    }
                } footer: {
                    Text("Removes cookies, caches and site storage, which signs you out of websites in that profile.")
                }
            }
            if let outcome {
                Section {
                    Text(outcome).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear all history?", isPresented: $confirmingHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { clearHistory() }
        }
        .confirmationDialog(
            "Clear website data for \(profileToClear?.name ?? "this profile")?",
            isPresented: Binding(get: { profileToClear != nil }, set: { if !$0 { profileToClear = nil } }),
            titleVisibility: .visible,
            presenting: profileToClear
        ) { profile in
            Button("Clear Website Data", role: .destructive) { clearWebsiteData(for: profile) }
        }
    }

    private func clearHistory() {
        guard let history = browser.history else { return }
        Task {
            do {
                try await history.clear()
                outcome = "History cleared."
            } catch {
                Self.logger.error("history clear failed: \(error.localizedDescription, privacy: .public)")
                outcome = "Orbit couldn't clear history: \(error.localizedDescription)"
            }
        }
    }

    private func clearWebsiteData(for profile: Profile) {
        let store = WKWebsiteDataStore(forIdentifier: profile.id)
        Task {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            outcome = "Website data for \(profile.name) cleared."
        }
    }
}

// MARK: - Temporary space

// the same per-device keys as the mac, so the switches mean the same thing there; they never sync.
private struct TemporarySpaceSection: View {
    @Environment(MobileBrowser.self) private var browser
    @AppStorage(TemporarySpaceSettings.enabledKey, store: OrbitDefaults.standard) private var isEnabled = true
    @AppStorage(TemporarySpaceSettings.opensAtLaunchKey, store: OrbitDefaults.standard) private var opensAtLaunch = true
    @AppStorage(TemporaryTabRetention.key, store: OrbitDefaults.standard) private var retention = TemporaryTabRetention.defaultChoice

    var body: some View {
        Section {
            Toggle("Show Temporary Space", isOn: $isEnabled)
            Toggle("Open Orbit in Temporary Space", isOn: $opensAtLaunch)
                .disabled(!isEnabled)
            Picker("Keep Tabs", selection: $retention) {
                ForEach(TemporaryTabRetention.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!isEnabled)
        } header: {
            Text("Temporary Space")
        } footer: {
            Text("\(retention.explanation). History and website data are kept as usual; this is not private browsing.")
        }
        .onChange(of: isEnabled) { browser.services.applyTemporarySpacePreference() }
        .onChange(of: retention) { browser.services.applyTemporaryTabRetention() }
    }
}

// MARK: - Default browser

private struct DefaultBrowserSection: View {
    var body: some View {
        Section {
            Button {
                guard let url = URL(string: UIApplication.openDefaultApplicationsSettingsURLString) else { return }
                UIApplication.shared.open(url)
            } label: {
                Label("Default Browser App", systemImage: "safari")
            }
        } footer: {
            Text("Opens Settings, where you can choose Orbit as the app that opens web links.")
        }
    }
}

// MARK: - About

private struct AboutSection: View {
    var body: some View {
        Section("About") {
            LabeledContent("Version", value: Self.info("CFBundleShortVersionString"))
            LabeledContent("Build", value: Self.info("CFBundleVersion"))
        }
    }

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "Unknown"
    }
}
