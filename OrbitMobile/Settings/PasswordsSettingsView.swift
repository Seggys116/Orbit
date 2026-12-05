import AuthenticationServices
import SwiftUI
import UIKit

// the ios counterpart of the mac's passwords pane. there is no passwords helper to pair with on ios: the keyboard fills from
// the password manager chosen in settings, orbit offers to save sign-ins to it, and pages use passkeys through webauthn.
struct PasswordsSettingsView: View {
    @State private var passwords = MobilePasswords.shared
    @State private var settingsError: String?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Image(systemName: MobilePasswords.canSavePasswords ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(MobilePasswords.canSavePasswords ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                } label: {
                    Text(Self.saveTitle)
                    Text(Self.saveDetail).font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    open { try await ASSettingsHelper.openCredentialProviderAppSettings() }
                } label: {
                    Label("Password Options", systemImage: "key")
                }
                Button {
                    open { try await ASSettingsHelper.openVerificationCodeAppSettings() }
                } label: {
                    Label("Verification Codes", systemImage: "number")
                }
            } header: {
                Text("Passwords")
            } footer: {
                Text("Orbit keeps no passwords of its own. Sign-in fields show your saved passwords and codes above the keyboard, from the password app you choose in Settings.")
            }

            Section {
                LabeledContent {
                    switch passwords.passkeyState {
                    case .notDetermined:
                        Button("Allow") { Task { await passwords.enablePasskeys() } }
                            .buttonStyle(.glassProminent)
                    case .denied:
                        Button("Settings") { openAppSettings() }
                            .buttonStyle(.glass)
                    case .authorized, .unavailable:
                        EmptyView()
                    }
                } label: {
                    Text(Self.passkeyTitle(passwords.passkeyState))
                    Text(Self.passkeyDetail(passwords.passkeyState)).font(.footnote).foregroundStyle(.secondary)
                }
                if MobilePasswords.isDeviceConfiguredForPasskeys == false, passwords.passkeyState != .unavailable {
                    Text("This \(UIDevice.current.model) has no passkey store set up. Turn on iCloud Keychain, or a password app that keeps passkeys, under Password Options.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Passkeys")
            }

            if let settingsError {
                Section {
                    Text(settingsError).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Passwords")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { passwords.refreshPasskeyState() }
    }

    private static var saveTitle: String {
        MobilePasswords.canSavePasswords ? "Offers to Save Passwords" : "Saving Not Available"
    }

    private static var saveDetail: String {
        if MobilePasswords.canSavePasswords {
            return "After you sign in, Orbit asks whether to save the password to your password app."
        }
        if MobilePasswords.hasDefaultBrowserEntitlement {
            return "Saving passwords from Orbit needs iOS 26.2 or later."
        }
        return "iOS lets only apps it approves as web browsers save passwords for every site, and this build of Orbit is not signed as one yet."
    }

    static func passkeyTitle(_ state: PasskeyAuthorizationState) -> String {
        switch state {
        case .authorized: return "Passkeys Allowed"
        case .notDetermined: return "Passkeys Not Set Up"
        case .denied: return "Passkeys Turned Off"
        case .unavailable: return "Passkeys Not Available"
        }
    }

    static func passkeyDetail(_ state: PasskeyAuthorizationState) -> String {
        switch state {
        case .authorized:
            return "Sites that sign in with a passkey can use your saved passkeys."
        case .notDetermined:
            return "Let sites use your saved passkeys. iOS also asks the first time a site wants one."
        case .denied:
            return "iOS does not let Orbit use your passkeys. Turn them on for Orbit in Settings."
        case .unavailable:
            return "iOS opens passkeys to every site only in apps it approves as web browsers, and this build of Orbit is not signed as one yet."
        }
    }

    private func open(_ action: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await action()
                settingsError = nil
            } catch {
                settingsError = "Settings didn't open: \(error.localizedDescription)"
            }
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
