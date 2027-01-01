import Foundation

nonisolated public final class ContentBlocker: NSObject, @unchecked Sendable {

    // lock guards this header; accessed from the main actor and the engine's IO thread.
    private let lock = NSLock()
    private var ruleSet = ContentBlockerRuleSet()
    private var enabled = false
    private var allowlist: Set<String> = []
    private var blockedCount: UInt64 = 0
    private var perHostBlockedCount: [String: UInt64] = [:]
    private var report = ContentBlockingEngineReport()
    private var revision: UInt64 = 0

    public override init() {
        super.init()
    }

    // MARK: - Configuration

    /// Changes whenever the rule set, the allowlist or the enabled flag changes, so an engine can tell a re-push of the same
    /// configuration from a real change without comparing rules.
    public var configurationRevision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return revision
    }

    public func setRuleSet(_ newValue: ContentBlockerRuleSet) {
        lock.lock()
        ruleSet = newValue
        revision &+= 1
        lock.unlock()
    }

    public var currentRuleSet: ContentBlockerRuleSet {
        lock.lock()
        defer { lock.unlock() }
        return ruleSet
    }

    public var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return enabled
        }
        set {
            lock.lock()
            if enabled != newValue { revision &+= 1 }
            enabled = newValue
            lock.unlock()
        }
    }

    public func setAllowlist(_ hosts: Set<String>) {
        lock.lock()
        let lowered = Set(hosts.map { $0.lowercased() })
        if lowered != allowlist { revision &+= 1 }
        allowlist = lowered
        lock.unlock()
    }

    public var allowlistedHosts: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return allowlist
    }

    public func isAllowlisted(host: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return Self.allowlist(allowlist, covers: host.lowercased())
    }

    private static func allowlist(_ hosts: Set<String>, covers host: String) -> Bool {
        if hosts.contains(host) { return true }
        return hosts.contains { ContentBlockingURL.host(host, matchesDomain: $0) }
    }

    // MARK: - Engine report

    public var engineReport: ContentBlockingEngineReport {
        lock.lock()
        defer { lock.unlock() }
        return report
    }

    public func setEngineReport(_ newValue: ContentBlockingEngineReport) {
        lock.lock()
        report = newValue
        lock.unlock()
        NotificationCenter.default.post(name: .contentBlockingEngineReportDidChange, object: self)
    }

    // MARK: - Counters

    public var blockedRequestCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return blockedCount
    }

    public func blockedRequestCount(forDocumentHost host: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return perHostBlockedCount[host.lowercased()] ?? 0
    }

    // For engines that learn of a blocked request from the platform instead of calling decision().
    public func recordBlockedRequest(documentHost: String?) {
        lock.lock()
        blockedCount &+= 1
        if let documentHost {
            perHostBlockedCount[documentHost.lowercased(), default: 0] &+= 1
        }
        lock.unlock()
    }

    public func resetCounters() {
        lock.lock()
        blockedCount = 0
        perHostBlockedCount.removeAll()
        lock.unlock()
    }

    // MARK: - Decisions

    public func decision(
        forURL urlString: String,
        documentURL documentURLString: String,
        resourceType: ContentBlockingResourceType
    ) -> ContentBlockingDecision {
        lock.lock()
        let isOn = enabled
        let rules = ruleSet
        let hosts = allowlist
        lock.unlock()

        guard isOn else { return .disabled }

        let documentHost = ContentBlockingURL.host(ofURLString: documentURLString)
        if let documentHost, Self.allowlist(hosts, covers: documentHost) {
            return .allowlistedSite(host: documentHost)
        }

        let decision = rules.decision(
            forURL: urlString,
            documentURL: documentURLString,
            resourceType: resourceType
        )

        if decision.preventedOriginalResponse {
            lock.lock()
            blockedCount &+= 1
            if let documentHost {
                perHostBlockedCount[documentHost, default: 0] &+= 1
            }
            lock.unlock()
        }
        return decision
    }

    @objc(shouldBlockURL:documentURL:resourceType:)
    public func shouldBlock(url: String, documentURL: String, resourceType: Int) -> Bool {
        let type = ContentBlockingResourceType(rawValue: resourceType) ?? .other
        return decision(forURL: url, documentURL: documentURL, resourceType: type).isBlocked
    }

    public func stubPayload(
        for substitution: RedirectSubstitution,
        resourceType: ContentBlockingResourceType
    ) -> (mimeType: String, content: [UInt8]) {
        switch substitution {
        case .resource(let resource):
            return (resource.mimeType, resource.content)
        case .empty:
            return (RedirectResourceLibrary.mimeTypeForEmptyStub(resourceType: resourceType), [])
        }
    }

    public func cosmeticStyleSheet(forHost host: String) -> String {
        cosmeticStyleSheet(forDocumentURL: "https://\(host.lowercased())/")
    }

    public func cosmeticStyleSheet(forDocumentURL documentURLString: String) -> String {
        cosmeticStyleSheet(forDocumentURL: documentURLString, fallback: nil)
    }

    func cosmeticStyleSheet(forDocumentURL documentURLString: String, fallback: ContentBlockerRuleSet?) -> String {
        lock.lock()
        let isOn = enabled
        let rules = ruleSet
        let hosts = allowlist
        lock.unlock()

        guard isOn else { return "" }
        let lowered = (ContentBlockingURL.host(ofURLString: documentURLString) ?? documentURLString).lowercased()
        guard !Self.allowlist(hosts, covers: lowered) else { return "" }

        if let fallback, fallback.revision == rules.revision {
            return fallback.cosmeticStyleSheet(forDocumentURL: documentURLString)
        }
        return rules.cosmeticStyleSheet(forDocumentURL: documentURLString)
    }
}
