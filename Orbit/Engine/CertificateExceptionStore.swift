import CryptoKit
import Foundation
import os
import Security

/// One "Proceed Anyway", kept until it is removed. `fingerprint` is nil for outdated encryption, which belongs to the host rather than to a certificate.
nonisolated struct CertificateException: Codable, Hashable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case certificate
        case outdatedEncryption
    }

    var kind: Kind
    var profile: String
    var host: String
    var port: Int
    var fingerprint: String?
    var subject: String
    var approvedAt: Date
}

nonisolated final class CertificateExceptionStore: Sendable {

    static let shared = CertificateExceptionStore(fileURL: defaultFileURL)
    /// Never written to disk. For incognito and other non-persistent sessions.
    static let ephemeral = CertificateExceptionStore(fileURL: nil)

    static func store(persistent: Bool) -> CertificateExceptionStore {
        persistent ? shared : ephemeral
    }

    static var defaultFileURL: URL {
        OrbitDataRoot.processDefault.url
            .appendingPathComponent("CertificateExceptions", isDirectory: true)
            .appendingPathComponent("certificate-exceptions.json", isDirectory: false)
    }

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "CertificateExceptionStore")

    private nonisolated struct Site: Hashable, Sendable {
        var profile: String
        var host: String
        var port: Int

        init(host: String, port: Int, profile: String) {
            self.profile = profile
            self.host = CertificateExceptionStore.normalizedHost(host)
            self.port = port
        }
    }

    private nonisolated struct State: Sendable {
        var isLoaded = false
        var approvals: [Site: [CertificateException]] = [:]
        // a page already on screen keeps its "not secure" mark after its approval is removed.
        var withdrawn: [Site: [CertificateException]] = [:]
    }

    private nonisolated struct Document: Codable, Sendable {
        var version = 1
        var exceptions: [CertificateException]
    }

    private let fileURL: URL?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = DispatchQueue(label: "com.orbit.browser.certificate-exceptions", qos: .utility)

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if fileURL != nil {
            writer.async { [self] in access { _ in } }
        }
    }

    // MARK: - Certificates

    func isApproved(trust: SecTrust, host: String, port: Int, profile: String) -> Bool {
        guard let leaf = Self.leaf(of: trust) else { return false }
        return isApproved(certificateDER: leaf.der, host: host, port: port, profile: profile)
    }

    func isApproved(certificateDER: Data, host: String, port: Int, profile: String) -> Bool {
        let fingerprint = Self.fingerprint(of: certificateDER)
        return approvals(at: Site(host: host, port: port, profile: profile))
            .contains { $0.kind == .certificate && $0.fingerprint == fingerprint }
    }

    func approve(trust: SecTrust, host: String, port: Int, profile: String) {
        guard let leaf = Self.leaf(of: trust) else { return }
        approve(certificateDER: leaf.der, subject: leaf.subject, host: host, port: port, profile: profile)
    }

    func approve(certificateDER: Data, subject: String, host: String, port: Int, profile: String) {
        record(.certificate, fingerprint: Self.fingerprint(of: certificateDER), subject: subject,
               at: Site(host: host, port: port, profile: profile))
    }

    /// The latest approval of another certificate for this host, nil when this one is approved or none ever was.
    func previouslyApprovedDifferent(trust: SecTrust, host: String, port: Int, profile: String) -> CertificateException? {
        guard let leaf = Self.leaf(of: trust) else { return nil }
        return previouslyApprovedDifferent(certificateDER: leaf.der, host: host, port: port, profile: profile)
    }

    func previouslyApprovedDifferent(certificateDER: Data, host: String, port: Int, profile: String) -> CertificateException? {
        let fingerprint = Self.fingerprint(of: certificateDER)
        let certificates = approvals(at: Site(host: host, port: port, profile: profile)).filter { $0.kind == .certificate }
        guard !certificates.contains(where: { $0.fingerprint == fingerprint }) else { return nil }
        return certificates.max { $0.approvedAt < $1.approvedAt }
    }

    // MARK: - Outdated encryption

    func isOutdatedEncryptionApproved(host: String, port: Int, profile: String) -> Bool {
        approvals(at: Site(host: host, port: port, profile: profile)).contains { $0.kind == .outdatedEncryption }
    }

    func approveOutdatedEncryption(host: String, port: Int, profile: String) {
        record(.outdatedEncryption, fingerprint: nil, subject: "", at: Site(host: host, port: port, profile: profile))
    }

    // MARK: - Display

    func exceptions(host: String, port: Int, profile: String) -> [CertificateException] {
        approvals(at: Site(host: host, port: port, profile: profile)).sorted { $0.approvedAt > $1.approvedAt }
    }

    func exceptions(for url: URL, profile: String) -> [CertificateException] {
        guard let site = Self.site(of: url, profile: profile) else { return [] }
        return approvals(at: site).sorted { $0.approvedAt > $1.approvedAt }
    }

    /// True when the page only loads because someone proceeded past a warning. Pass a nil trust until its document has committed.
    func isNotSecure(url: URL, trust: SecTrust?, profile: String) -> Bool {
        let der = trust.flatMap { Self.leaf(of: $0)?.der }
        return isNotSecure(url: url, certificateDER: der, profile: profile)
    }

    func isNotSecure(url: URL, certificateDER: Data?, profile: String) -> Bool {
        guard let site = Self.site(of: url, profile: profile) else { return false }
        let known = access { ($0.approvals[site] ?? []) + ($0.withdrawn[site] ?? []) }
        guard !known.isEmpty else { return false }
        guard let certificateDER, !known.contains(where: { $0.kind == .outdatedEncryption }) else { return true }
        let fingerprint = Self.fingerprint(of: certificateDER)
        return known.contains { $0.fingerprint == fingerprint }
    }

    // MARK: - Removal

    func remove(host: String, port: Int, profile: String) {
        let site = Site(host: host, port: port, profile: profile)
        removeSites { $0 == site }
    }

    func removeAll(profile: String) {
        removeSites { $0.profile == profile }
    }

    func removeAll() {
        removeSites { _ in true }
    }

    /// Returns once every change made so far is on disk.
    func flush() {
        writer.sync {}
    }

    static func fingerprint(of certificateDER: Data) -> String {
        SHA256.hash(data: certificateDER).map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint(of trust: SecTrust) -> String? {
        leaf(of: trust).map { fingerprint(of: $0.der) }
    }

    // MARK: - State

    private func access<Result: Sendable>(_ body: @Sendable (inout State) -> Result) -> Result {
        state.withLock { state in
            if !state.isLoaded {
                state.isLoaded = true
                for exception in Self.load(from: fileURL) {
                    let site = Site(host: exception.host, port: exception.port, profile: exception.profile)
                    state.approvals[site, default: []].append(exception)
                }
            }
            return body(&state)
        }
    }

    private func approvals(at site: Site) -> [CertificateException] {
        access { $0.approvals[site] ?? [] }
    }

    private func record(_ kind: CertificateException.Kind, fingerprint: String?, subject: String, at site: Site) {
        let exception = CertificateException(
            kind: kind, profile: site.profile, host: site.host, port: site.port,
            fingerprint: fingerprint, subject: subject, approvedAt: Date()
        )
        access { state in
            state.approvals[site, default: []].removeAll { $0.kind == kind && $0.fingerprint == fingerprint }
            state.approvals[site, default: []].append(exception)
        }
        scheduleWrite()
    }

    private func removeSites(where matches: @Sendable (Site) -> Bool) {
        let changed = access { state in
            let sites = state.approvals.keys.filter(matches)
            for site in sites {
                state.withdrawn[site, default: []] += state.approvals.removeValue(forKey: site) ?? []
            }
            return !sites.isEmpty
        }
        if changed { scheduleWrite() }
    }

    // MARK: - Persistence

    private func scheduleWrite() {
        guard let fileURL else { return }
        writer.async { [self] in
            Self.write(access { $0.approvals.values.flatMap { $0 } }, to: fileURL)
        }
    }

    private static func load(from file: URL?) -> [CertificateException] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let document = try? decoder.decode(Document.self, from: data) else {
            logger.error("ignoring unreadable certificate exceptions at \(file.path, privacy: .public)")
            return []
        }
        return document.exceptions
    }

    private static func write(_ exceptions: [CertificateException], to file: URL) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(Document(exceptions: exceptions)).write(to: file, options: .atomic)
        } catch {
            logger.error("could not write certificate exceptions: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Keys

    private static func site(of url: URL, profile: String) -> Site? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "wss",
              let host = url.host(percentEncoded: false), !host.isEmpty
        else { return nil }
        return Site(host: host, port: url.port ?? 443, profile: profile)
    }

    private static func normalizedHost(_ host: String) -> String {
        var normalized = host.lowercased()
        if normalized.hasPrefix("["), normalized.hasSuffix("]") {
            normalized = String(normalized.dropFirst().dropLast())
        }
        while normalized.hasSuffix(".") { normalized.removeLast() }
        return normalized
    }

    private static func leaf(of trust: SecTrust) -> (der: Data, subject: String)? {
        guard let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return nil }
        return (SecCertificateCopyData(certificate) as Data, SecCertificateCopySubjectSummary(certificate) as String? ?? "")
    }
}
