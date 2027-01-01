import AuthenticationServices
import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

// the ios side of the mac's passwords and passkeys support. ios has no passwords helper for browsers, so filling is the
// keyboard's own autofill; orbit captures a finished sign-in with the mac's page script, asks the person, and hands the login
// to the system password manager through ASCredentialDataManager. passkeys are wkwebview's own webauthn, which orbit asks
// ios to open to the person's passkeys the first time a page wants one, as on the mac.

struct MobilePasswordSavePrompt: Identifiable, Equatable {
    let id = UUID()
    let tabID: TabID
    // the origin as a person reads it, such as accounts.example.com or localhost:3000.
    let site: String
    let username: String
    fileprivate let origin: URL
    fileprivate let password: String

    var title: String { "Save password for \(site)?" }

    static func == (lhs: MobilePasswordSavePrompt, rhs: MobilePasswordSavePrompt) -> Bool { lhs.id == rhs.id }
}

@MainActor
@Observable
final class MobilePasswords {
    static let shared = MobilePasswords()

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "MobilePasswords")

    private(set) var savePrompt: MobilePasswordSavePrompt?
    private(set) var passkeyState: PasskeyAuthorizationState = PasskeyAuthorization.state

    @ObservationIgnored private var pages: [TabID: PageState] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private final class PageState {
        weak var webView: WKWebView?
        let isPersistent: Bool
        var pending: (submission: PasswordSubmission, date: Date, committed: Bool)?
        var stepMemory: PasswordStepMemory?
        var sawLoginForm = false
        var decisionTicket = 0

        init(webView: WKWebView) {
            self.webView = webView
            isPersistent = webView.configuration.websiteDataStore.isPersistent
        }
    }

    private init() {
        let center = NotificationCenter.default
        let refresh: @Sendable (Notification) -> Void = { _ in
            Task { @MainActor in MobilePasswords.shared.refreshPasskeyState() }
        }
        observers.append(center.addObserver(forName: .orbitPasskeyAuthorizationDidChange, object: nil, queue: .main, using: refresh))
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: refresh))
    }

    // MARK: availability

    // ASCredentialDataManager saves for any site only in an app with the default browser entitlement (or for its own associated domains).
    static var hasDefaultBrowserEntitlement: Bool {
        (EmbeddedEntitlements.current()[PasskeyAuthorization.defaultBrowserEntitlement] as? Bool) == true
    }

    static var canSavePasswords: Bool {
        guard #available(iOS 26.2, *) else { return false }
        return hasDefaultBrowserEntitlement
    }

    // nil before ios 26.2, where apple added the check.
    static var isDeviceConfiguredForPasskeys: Bool? {
        guard #available(iOS 26.2, *) else { return nil }
        return ASAuthorizationWebBrowserPublicKeyCredentialManager.isDeviceConfiguredForPasskeys
    }

    func refreshPasskeyState() {
        passkeyState = PasskeyAuthorization.state
    }

    func enablePasskeys() async {
        passkeyState = await PasskeyAuthorization.request()
    }

    // MARK: pages

    // once per tab, before its first load: every tab has its own configuration and so its own user content controller.
    func attach(_ tab: WebTab) {
        let controller = tab.webView.configuration.userContentController
        if PasskeyAuthorization.wantsFirstUseProbe {
            controller.add(MobilePasskeyProbe.shared, contentWorld: .page, name: PasskeyAuthorization.probeHandlerName)
            controller.addUserScript(WKUserScript(
                source: PasskeyAuthorization.probeSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: .page
            ))
        }
        let page = PageState(webView: tab.webView)
        // a non-persistent store keeps nothing, so nothing typed into it is offered for saving.
        guard Self.canSavePasswords, page.isPersistent else { return }
        pages[tab.id] = page
        let world = WKContentWorld.world(name: PasswordAutofillScript.worldName)
        controller.add(MobilePasswordsBridge.shared, contentWorld: world, name: PasswordAutofillScript.handlerName)
        controller.addUserScript(WKUserScript(
            source: PasswordAutofillScript.source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: world
        ))
    }

    func detach(_ tabID: TabID) {
        pages[tabID] = nil
    }

    func forget(_ tabID: TabID) {
        pages[tabID] = nil
        if savePrompt?.tabID == tabID { savePrompt = nil }
    }

    fileprivate func handle(_ message: WKScriptMessage) {
        guard let webView = message.webView,
              let (tabID, page) = pages.first(where: { $0.value.webView === webView }).map({ ($0.key, $0.value) }),
              let body = message.body as? [String: Any],
              let type = body["t"] as? String
        else { return }
        let security = message.frameInfo.securityOrigin
        guard let origin = PasswordAutofillPolicy.origin(scheme: security.protocol, host: security.host, port: security.port) else { return }
        switch type {
        case "submit":
            noteSubmission(body, origin: origin, page: page, tabID: tabID)
        case "page":
            guard message.frameInfo.isMainFrame, body["loginForm"] as? Bool == true else { return }
            // a sign-in form on the page the sign-in led to means it did not succeed.
            page.sawLoginForm = true
            if page.pending?.committed == true { page.pending = nil }
        default:
            // fields are filled by the keyboard's autofill on ios, so focus and placement reports have no reader here.
            break
        }
    }

    private func noteSubmission(_ body: [String: Any], origin: URL, page: PageState, tabID: TabID) {
        guard let username = PasswordAutofillPolicy.boundedString(body["username"], limit: PasswordAutofillPolicy.maxUsernameLength),
              let password = PasswordAutofillPolicy.boundedString(body["password"], limit: PasswordAutofillPolicy.maxPasswordLength),
              let step = PasswordSubmissionStep(rawValue: body["step"] as? String ?? "")
        else { return }
        let now = Date()
        if step == .username {
            if let memory = PasswordAutofillPolicy.stepMemory(origin: origin, username: username, now: now) { page.stepMemory = memory }
            return
        }
        guard var submission = PasswordAutofillPolicy.mergedSubmission(
            origin: origin, username: username, password: password,
            isNewPassword: body["newPassword"] as? Bool ?? false,
            wasAutoFilled: body["autofilled"] as? Bool ?? false,
            step: step, memory: page.stepMemory, now: now
        ) else { return }
        if body["via"] as? String == "removed" {
            // the page took its password field away, so the sign-in is over; a submit moments earlier may know the username this report lost.
            if let pending = page.pending, pending.submission.password == submission.password, submission.username.isEmpty {
                submission = pending.submission
            }
            page.pending = nil
            offer(submission, tabID: tabID)
            return
        }
        page.pending = (submission, now, false)
    }

    func pageDidCommit(_ tab: WebTab) {
        guard let page = pages[tab.id], var pending = page.pending else { return }
        guard Date().timeIntervalSince(pending.date) <= PasswordAutofillPolicy.submissionLifetime else {
            page.pending = nil
            return
        }
        pending.committed = true
        page.pending = pending
        page.sawLoginForm = false
        scheduleDecision(for: tab.id, after: 8)
    }

    func pageDidFinish(_ tab: WebTab) {
        guard pages[tab.id]?.pending?.committed == true else { return }
        // the page script looks for a sign-in form about 0.7 s after load.
        scheduleDecision(for: tab.id, after: 1)
    }

    private func scheduleDecision(for tabID: TabID, after delay: TimeInterval) {
        guard let page = pages[tabID] else { return }
        page.decisionTicket += 1
        let ticket = page.decisionTicket
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, let page = self.pages[tabID], page.decisionTicket == ticket,
                  let pending = page.pending, pending.committed else { return }
            page.pending = nil
            guard !page.sawLoginForm else { return }
            self.offer(pending.submission, tabID: tabID)
        }
    }

    // MARK: saving

    private func offer(_ submission: PasswordSubmission, tabID: TabID) {
        guard case .save(let username) = SystemPasswordPolicy.unlistedSaveDecision(submission: submission, now: Date()) else { return }
        savePrompt = MobilePasswordSavePrompt(
            tabID: tabID,
            site: PasswordAutofillPolicy.displayOrigin(submission.origin.absoluteString),
            username: username,
            origin: submission.origin,
            password: submission.password
        )
    }

    func dismissSavePrompt(_ prompt: MobilePasswordSavePrompt) {
        if savePrompt == prompt { savePrompt = nil }
    }

    func save(_ prompt: MobilePasswordSavePrompt, anchor: UIWindow?) {
        dismissSavePrompt(prompt)
        guard #available(iOS 26.2, *), let anchor, let scope = ASAutoFillURLScope(url: prompt.origin) else {
            announceSaveFailed(nil)
            return
        }
        let credential = ASPasswordCredential(user: prompt.username, password: prompt.password)
        Task { @MainActor in
            do {
                // ios reports no outcome here: success only means the request was well formed, and the password manager shows its own ui.
                try await ASCredentialDataManager().save(password: credential, for: scope, title: nil, anchor: anchor)
            } catch let error as ASAuthorizationError where error.code == .canceled {
                return
            } catch {
                Self.logger.error("the system password manager refused a save: \(String(describing: error), privacy: .public)")
                self.announceSaveFailed(error)
            }
        }
    }

    private func announceSaveFailed(_ error: Error?) {
        MobileToastCenter.shared.show(
            "Couldn't Save Password",
            body: error.map { $0.localizedDescription } ?? "This version of iOS can't save passwords from Orbit.",
            symbol: "key.slash",
            duration: .seconds(4)
        )
    }
}

// routes the password script's messages from every tab to MobilePasswords.
final class MobilePasswordsBridge: NSObject, WKScriptMessageHandler {
    static let shared = MobilePasswordsBridge()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MobilePasswords.shared.handle(message)
    }
}

// the first webauthn call on any page asks ios, once, to let orbit use the person's passkeys.
final class MobilePasskeyProbe: NSObject, WKScriptMessageHandler {
    static let shared = MobilePasskeyProbe()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        PasskeyAuthorization.requestOnFirstUse()
    }
}

// MARK: - prompt

extension View {
    func passwordSavePrompt() -> some View { modifier(PasswordSavePromptHost()) }
}

// shows the prompt in the window whose page asked for it, under the status bar where orbit's toasts sit.
private struct PasswordSavePromptHost: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    @State private var passwords = MobilePasswords.shared

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let prompt = passwords.savePrompt, browser.activeTab?.id == prompt.tabID {
                PasswordSavePromptCard(prompt: prompt) {
                    passwords.save(prompt, anchor: browser.windowScene?.keyWindow ?? browser.windowScene?.windows.first)
                } onNotNow: {
                    passwords.dismissSavePrompt(prompt)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .frame(maxWidth: 520)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(MobileMotion.standard, value: passwords.savePrompt)
    }
}

struct PasswordSavePromptCard: View {
    var prompt: MobilePasswordSavePrompt
    var onSave: () -> Void
    var onNotNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(prompt.title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(prompt.username)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            GlassEffectContainer {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Not Now", action: onNotNow)
                        .buttonStyle(.glass)
                    Button("Save", action: onSave)
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(prompt.title)
    }
}
