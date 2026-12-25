import Foundation
import Security
import WebKit

extension WebKitWebContents {

    /// The leaf certificate WebKit validated for the current document, nil for a page that was not served over TLS.
    func currentCertificate() -> SiteCertificate? {
        guard let url = webView.url ?? navigationState.url,
              url.scheme?.caseInsensitiveCompare("https") == .orderedSame,
              let trust = webView.serverTrust
        else { return nil }
        return Self.siteCertificate(from: trust, host: url.host ?? "")
    }

    static func siteCertificate(from trust: SecTrust, host: String) -> SiteCertificate? {
        let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
        guard let leaf = chain.first else { return nil }
        // Subject, issuer, and validity are one certificate read. Separate copies parsed the leaf three times.
        let values = SecCertificateCopyValues(leaf, [
            kSecOIDX509V1SubjectName,
            kSecOIDX509V1IssuerName,
            kSecOIDX509V1ValidityNotBefore,
            kSecOIDX509V1ValidityNotAfter,
        ] as CFArray, nil) as? [String: Any]
        let subject = commonName(values?[kSecOIDX509V1SubjectName as String])
            ?? (SecCertificateCopySubjectSummary(leaf) as String?)
            ?? host
        let issuer = commonName(values?[kSecOIDX509V1IssuerName as String])
            ?? chain.dropFirst().first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
            ?? ""
        return SiteCertificate(
            subject: subject,
            issuer: issuer,
            validFrom: certificateDate(values?[kSecOIDX509V1ValidityNotBefore as String]),
            validUntil: certificateDate(values?[kSecOIDX509V1ValidityNotAfter as String]),
            serialNumber: serialNumber(of: leaf)
        )
    }

    /// Same common-name walk as `distinguishedName`: CN OID, the "CN" label, then a localized "Common Name".
    private static func commonName(_ entry: Any?) -> String? {
        guard let entry = entry as? [String: Any],
              let parts = entry[kSecPropertyKeyValue as String] as? [[String: Any]]
        else { return nil }
        for part in parts {
            let label = (part[kSecPropertyKeyLabel as String] as? String) ?? ""
            if label == "2.5.4.3" || label == "CN" || label.localizedCaseInsensitiveContains("Common Name") {
                return part[kSecPropertyKeyValue as String] as? String
            }
        }
        return nil
    }

    /// Same date walk as the certificate-problem path: a Date, a reference-date interval, or a number.
    private static func certificateDate(_ entry: Any?) -> Date? {
        guard let entry = entry as? [String: Any] else { return nil }
        let value = entry[kSecPropertyKeyValue as String]
        if let date = value as? Date { return date }
        if let interval = value as? TimeInterval { return Date(timeIntervalSinceReferenceDate: interval) }
        if let number = value as? NSNumber { return Date(timeIntervalSinceReferenceDate: number.doubleValue) }
        return nil
    }

    private static func serialNumber(of certificate: SecCertificate) -> String? {
        guard let data = SecCertificateCopySerialNumberData(certificate, nil) as Data?, !data.isEmpty else { return nil }
        return data.map { String(format: "%02X", $0) }.joined()
    }

    var certificateExceptions: CertificateExceptionStore { .store(persistent: webKitSession.isPersistent) }

    /// Nil when the user already accepted this certificate for this host, so nothing is asked.
    nonisolated static func unapproved(
        _ problem: CertificateProblem?, trust: SecTrust, space: URLProtectionSpace,
        exceptions: CertificateExceptionStore, profile: String
    ) -> CertificateProblem? {
        guard var problem, !exceptions.isApproved(trust: trust, host: space.host, port: space.port, profile: profile) else { return nil }
        if let previous = exceptions.previouslyApprovedDifferent(trust: trust, host: space.host, port: space.port, profile: profile) {
            let date = previous.approvedAt.formatted(date: .abbreviated, time: .omitted)
            problem.reason = "The certificate has changed since you approved it on \(date). \(problem.reason)"
        }
        return problem
    }

    /// Asks about an untrusted certificate and remembers a "Proceed Anyway".
    func acceptsCertificate(_ trust: SecTrust, space: URLProtectionSpace, problem: CertificateProblem) async -> Bool {
        // Another tab may have approved it since this challenge was evaluated.
        if certificateExceptions.isApproved(trust: trust, host: space.host, port: space.port, profile: webKitSession.identifier) { return true }
        let question = CertificateExceptionStore.fingerprint(of: trust) ?? ""
        guard await trustDecision(for: space, question: question, problem: problem) else {
            extras.refusedCertificate = true
            return false
        }
        if !isClosed {
            certificateExceptions.approve(trust: trust, host: space.host, port: space.port, profile: webKitSession.identifier)
        }
        return true
    }

    /// `problem` is what the exception overlooked, nil when the certificate needed none.
    func noteConnectionOpened(to space: URLProtectionSpace, trust: SecTrust, problem: CertificateProblem?) {
        let site = Self.trustDecisionKey(host: space.host, port: space.port)
        webKitSession.openedOnException[site, default: OpenedOnException()].certificate = problem.map { ($0, trust) }
    }

    /// Leaves the page before it in place, unless what is still on screen came from the refused site.
    func finishRefusedCertificate(failingURL: URL?) {
        extras.refusedCertificate = false
        extras.requestedLoadURL = nil
        let refused = failingURL ?? navigationState.url
        let live = webView.url
        navigationState.isLoading = false
        if let live { navigationState.url = live }
        publishNavigation()
        let isStillShowing = live?.scheme?.lowercased() == "https" && live?.host == refused?.host && live?.port == refused?.port
        delegate?.webContents(self, didFailLoading: EngineError(code: isStillShowing ? .certificateInvalid : .cancelled, url: refused))
    }

    /// WebKit asks about a certificate only as a connection opens, so a page can arrive over one whose exception is gone.
    func arrivedOnRemovedException(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let space = Self.trustSpace(of: url),
              let opened = webKitSession.openedOnException[Self.trustDecisionKey(host: space.host, port: space.port)]
        else { return false }
        let profile = webKitSession.identifier
        if opened.usedOutdatedEncryption,
           !certificateExceptions.isOutdatedEncryptionApproved(host: space.host, port: space.port, profile: profile) { return true }
        guard let certificate = opened.certificate else { return false }
        return !certificateExceptions.isApproved(trust: certificate.trust, host: space.host, port: space.port, profile: profile)
    }

    func acceptsRemovedException(for url: URL) async -> Bool {
        guard let space = Self.trustSpace(of: url),
              let opened = webKitSession.openedOnException[Self.trustDecisionKey(host: space.host, port: space.port)]
        else { return true }
        if opened.usedOutdatedEncryption, !(await acceptsOutdatedEncryption(space: space, isMainDocument: true)) { return false }
        guard let certificate = opened.certificate else { return true }
        return await acceptsCertificate(certificate.trust, space: space, problem: certificate.problem)
    }

    private static func trustSpace(of url: URL) -> URLProtectionSpace? {
        guard let host = url.host else { return nil }
        return URLProtectionSpace(
            host: host, port: url.port ?? 443, protocol: "https", realm: nil,
            authenticationMethod: NSURLAuthenticationMethodServerTrust
        )
    }

    @objc(webView:authenticationChallenge:shouldAllowDeprecatedTLS:)
    func webView(
        _ webView: WKWebView,
        authenticationChallenge challenge: URLAuthenticationChallenge,
        shouldAllowDeprecatedTLS decisionHandler: @escaping (Bool) -> Void
    ) {
        let space = challenge.protectionSpace
        // Read now, while the URLs still describe the navigation that raised the challenge.
        let isMainDocument = Self.challengeIsForMainDocument(space, documentURLs: challengeDocumentURLs)
        Task { @MainActor in
            let isAccepted = await self.acceptsOutdatedEncryption(space: space, isMainDocument: isMainDocument)
            if isAccepted {
                let site = Self.trustDecisionKey(host: space.host, port: space.port)
                self.webKitSession.openedOnException[site, default: OpenedOnException()].usedOutdatedEncryption = true
            }
            decisionHandler(isAccepted)
        }
    }

    func acceptsOutdatedEncryption(space: URLProtectionSpace, isMainDocument: Bool) async -> Bool {
        let profile = webKitSession.identifier
        if certificateExceptions.isOutdatedEncryptionApproved(host: space.host, port: space.port, profile: profile) { return true }
        guard isMainDocument, !isClosed,
              await trustDecision(for: space, question: "outdated-encryption", problem: .outdatedEncryption(host: space.host)),
              !isClosed
        else { return false }
        certificateExceptions.approveOutdatedEncryption(host: space.host, port: space.port, profile: profile)
        return true
    }

    var challengeDocumentURLs: [URL?] {
        [navigationState.url, inFlightURL(), privateWebViewURL("_provisionalURL"), extras.redirectedLoadURL]
    }

    /// A question still on screen for the same address carries over: WebKit can raise it before it announces the navigation.
    func beginTrustDecisions(for url: URL) {
        let site = Self.trustDecisionKey(host: url.host ?? "", port: url.port ?? 443)
        extras.refusedCertificate = false
        extras.trustDecisions = extras.trustDecisions.filter { !$0.value.isAnswered && $0.value.site == site }
    }

    /// One answer per host question until the next main-frame navigation, refusals included so a repeat does not re-prompt.
    /// An acceptance lives only in the exception store, so removing the exception there is enough to be asked again.
    func trustDecision(for space: URLProtectionSpace, question: String, problem: CertificateProblem) async -> Bool {
        let site = Self.trustDecisionKey(host: space.host, port: space.port)
        let key = "\(site) \(question)"
        if let decided = extras.trustDecisions[key] { return await decided.task.value }
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            return await self.delegate?.webContents(self, allowCertificateProblem: problem) ?? false
        }
        // Stored before the wait, so a repeat that arrives while the interstitial is up shares this answer.
        extras.trustDecisions[key] = TrustDecision(site: site, task: task)
        let isAllowed = await task.value
        if extras.trustDecisions[key]?.task == task {
            extras.trustDecisions[key] = isAllowed ? nil : TrustDecision(site: site, task: task, isAnswered: true)
        }
        return isAllowed
    }

    /// Case and a trailing DNS dot are the same host. The port stays in the key so two ports do not share an answer.
    private static func trustDecisionKey(host: String, port: Int) -> String {
        var host = host.lowercased()
        while host.last == "." {
            host.removeLast()
        }
        return "\(host):\(port)"
    }

    /// `mixedContent` is nil until the document commits: before that `serverTrust` still belongs to the previous page.
    func securityLevel(for url: URL, mixedContent: Bool? = nil) -> SecurityLevel {
        let trust = mixedContent == nil ? nil : webView.serverTrust
        if certificateExceptions.isNotSecure(url: url, trust: trust, profile: webKitSession.identifier) { return .insecure }
        return Self.security(for: url, mixedContent: mixedContent ?? false)
    }

    /// Re-derives the lock state from WebKit. Mixed content can arrive long after the commit that set it.
    func refreshSecurity() {
        guard !isClosed, let url = webView.url, url == navigationState.url else { return }
        // Only https consults the mixed-content bit; other schemes ignore it.
        let mixedContent = url.scheme?.caseInsensitiveCompare("https") == .orderedSame && !webView.hasOnlySecureContent
        let level = securityLevel(for: url, mixedContent: mixedContent)
        guard level != navigationState.security else { return }
        navigationState.security = level
        delegate?.webContentsDidChangeNavigationState(self)
    }
}

struct OpenedOnException {
    var certificate: (problem: CertificateProblem, trust: SecTrust)?
    var usedOutdatedEncryption = false
}

struct TrustDecision {
    var site: String
    var task: Task<Bool, Never>
    var isAnswered = false
}

extension CertificateProblem {
    /// net::ERR_SSL_OBSOLETE_CIPHER.
    nonisolated static let outdatedEncryptionErrorCode = -172

    nonisolated var isOutdatedEncryption: Bool { errorCode == Self.outdatedEncryptionErrorCode }

    nonisolated static func outdatedEncryption(host: String) -> CertificateProblem {
        CertificateProblem(
            host: host,
            reason: "This site uses outdated encryption that others on the network may be able to read.",
            errorCode: outdatedEncryptionErrorCode
        )
    }
}
