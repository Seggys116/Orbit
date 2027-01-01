import CryptoKit
import Foundation
import ObjectiveC
import OSLog
import WebKit

// Owns the compiled rule lists and keeps every web view's user content controller in step with the blocker.
@MainActor
final class WebKitContentBlocking {

    nonisolated static let identifierPrefix = "orbit-cb-"
    private static let probeIdentifier = "orbit-cb-probe"
    private static let legacyIdentifier = "orbit-content-blocking"
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "WebKitContentBlocking")
    private static var associationKey: UInt8 = 0
    private static var cachedCapabilities: SafariRuleCapabilities?
    private static let runtime = ProcessInfo.processInfo.operatingSystemVersionString + "/" +
        (Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? UUID().uuidString)

    // WebKit reports blocked loads only through this private navigation delegate callback.
    static let countingSelector = NSSelectorFromString("_webView:contentRuleListWithIdentifier:performedAction:forURL:")

    static var canCountBlockedRequests: Bool {
        guard let actionClass = NSClassFromString("_WKContentRuleListAction") else { return false }
        return class_respondsToSelector(actionClass, NSSelectorFromString("blockedLoad"))
    }

    static var countingCapability: EngineCapabilities {
        canCountBlockedRequests ? .blockedRequestCounts : []
    }

    private let store: WKContentRuleListStore
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private var installed: [WKContentRuleList] = []
    private var generation = 0
    private var cosmeticFallback: ContentBlockerRuleSet?
    private var installedRevision: UInt64?

    func fallback(for controller: WKUserContentController) -> ContentBlockerRuleSet? {
        guard !installed.isEmpty, controllers.contains(controller),
              installedRevision == blocker?.configurationRevision else { return nil }
        return cosmeticFallback
    }

    private(set) var blocker: ContentBlocker?
    private(set) var lastReport = ContentBlockingEngineReport()

    init(store: WKContentRuleListStore = .default()) {
        self.store = store
    }

    var installedListCount: Int { installed.count }

    func install(on controller: WKUserContentController) {
        controllers.add(controller)
        objc_setAssociatedObject(controller, &Self.associationKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        for list in installed { controller.add(list) }
    }

    static func coordinator(for controller: WKUserContentController) -> WebKitContentBlocking? {
        objc_getAssociatedObject(controller, &associationKey) as? WebKitContentBlocking
    }

    /// Which blocker configuration the last accepted apply was for. Same blocker object and revision means the same
    /// rules, allowlist and enabled flag, so translating, planning and compiling again would rebuild identical lists.
    private struct AppliedIdentity: Equatable {
        var blocker: ObjectIdentifier?
        var revision: UInt64
    }

    private var appliedIdentity: AppliedIdentity?
    private var applyTask: Task<Void, Never>?

    // A disabled or absent blocker removes the lists from every web view at once.
    // Returns false when the configuration was already applied (or is being applied), so the caller can skip its own follow-up work.
    @discardableResult
    func apply(_ newBlocker: ContentBlocker?) async -> Bool {
        let identity = AppliedIdentity(
            blocker: newBlocker.map(ObjectIdentifier.init),
            revision: newBlocker?.configurationRevision ?? 0
        )
        if identity == appliedIdentity {
            // An identical request that arrives mid-apply still returns only once the lists are installed.
            await applyTask?.value
            return false
        }
        appliedIdentity = identity
        let task = Task { @MainActor in
            await self.applyUnconditionally(newBlocker)
            // A partial failure is retried by the next identical request instead of being remembered as done.
            if self.lastReport.failedRuleLists > 0, self.appliedIdentity == identity { self.appliedIdentity = nil }
        }
        applyTask = task
        await task.value
        return true
    }

    private func applyUnconditionally(_ newBlocker: ContentBlocker?) async {
        installedRevision = nil
        cosmeticFallback = nil
        blocker = newBlocker
        generation += 1
        let mine = generation

        guard let newBlocker, newBlocker.isEnabled else {
            replaceInstalled(with: [])
            lastReport = ContentBlockingEngineReport()
            newBlocker?.setEngineReport(lastReport)
            return
        }

        let revision = newBlocker.configurationRevision
        let ruleSet = newBlocker.currentRuleSet
        let allowlist = newBlocker.allowlistedHosts
        let runtime = Self.runtime
        let directory = ruleSet.cacheSource?.directory ?? FilterListStore.defaultDirectory()
        let cacheURL = directory.appendingPathComponent("webkit-rules-v1.cache")
        let cache = await RuleListCache.read(at: cacheURL, runtime: runtime)
        let capabilities = await resolveCapabilities(cached: cache?.capabilities.value)
        guard mine == generation else { return }
        let stamp = ruleSet.cacheSource.map {
            RuleListCache.Stamp(signature: $0.signature, allowlist: allowlist)
        }
        if let stamp, let cache, cache.capabilities.value == capabilities,
           let manifest = cache.manifest, manifest.stamp == stamp, manifest.isValid,
           let fallback = ruleSet.cosmeticFallback(indices: manifest.fallback),
           let lists = await lookUpAll(manifest.identifiers) {
            guard mine == generation else { return }
            cosmeticFallback = fallback
            installedRevision = revision
            replaceInstalled(with: lists)
            publish(manifest.report.value, to: newBlocker)
            return
        }
        guard mine == generation else { return }
        var (translation, coverage) = await Self.translate(ruleSet, capabilities: capabilities)
        guard mine == generation else { return }

        var compiled = await Self.plan(translation, allowlist: allowlist)
        var report = translation.report
        translation = SafariTranslation()
        if compiled.exceptionsDropped > 0 {
            report.note("Dropped \(compiled.exceptionsDropped) exception rule(s) beyond the per-list limit")
        }

        var lists: [WKContentRuleList] = []
        var genericOffset = 0
        var specificOffset = 0
        var planned = compiled.lists
        compiled.lists = []
        for index in planned.indices {
            guard mine == generation else { return }
            let kind = planned[index].kind
            let listIndex = planned[index].index
            let rules = DroppableRules(planned[index].rules)
            planned[index] = SafariRuleListPlan(kind: kind, index: listIndex, rules: [])
            let encoded = DroppableString(await Self.encode(rules.value))
            let identifier = await Self.identifier(kind: kind, index: listIndex, json: encoded.value)
            let hideCount = kind == .network ? 0 : rules.value.firstIndex { $0.action.selector == nil } ?? rules.value.count
            let list = await compilePrepared(
                kind: kind,
                index: listIndex,
                rules: rules,
                json: encoded,
                identifier: identifier,
                report: &report
            )
            if kind != .network {
                let generic = kind == .genericCosmetic
                let offset = generic ? genericOffset : specificOffset
                let indices = generic ? coverage.generic : coverage.specific
                for position in rules.dropped where position < hideCount {
                    coverage.fallback.append(indices[offset + position])
                }
                if generic { genericOffset += hideCount } else { specificOffset += hideCount }
            }
            rules.drop()
            encoded.value = ""
            if let list {
                lists.append(list)
            } else {
                report.failedRuleLists += 1
            }
        }
        planned = []
        guard mine == generation else { return }

        report.ruleLists = lists.count
        if report.failedRuleLists == 0 {
            cosmeticFallback = ruleSet.cosmeticFallback(indices: coverage.fallback)
            installedRevision = revision
        }
        replaceInstalled(with: lists)
        publish(report, to: newBlocker)
        let identifiers = lists.compactMap(\.identifier)
        if Self.cachedCapabilities != nil {
            let manifest = stamp.flatMap { key in
                report.failedRuleLists == 0 && identifiers.count == lists.count ? RuleListCache.Manifest(
                    stamp: key, identifiers: identifiers, report: .init(report), fallback: coverage.fallback
                ) : nil
            }
            if manifest != nil || cache == nil {
                await RuleListCache(runtime: runtime, capabilities: .init(capabilities), manifest: manifest).write(to: cacheURL)
            }
        }
        guard mine == generation else { return }
        await removeStaleLists(keeping: Set(identifiers), generation: mine)
    }

    private func publish(_ report: ContentBlockingEngineReport, to blocker: ContentBlocker) {
        lastReport = report
        blocker.setEngineReport(report)
        Self.logger.info(
            """
            Content rules: \(report.networkRules, privacy: .public) network, \
            \(report.cosmeticRules, privacy: .public) cosmetic in \(report.ruleLists, privacy: .public) list(s); \
            \(report.rulesDroppedAtCompile, privacy: .public) dropped at compile, \
            \(report.failedRuleLists, privacy: .public) list(s) failed, \
            \(report.skippedRegexRules, privacy: .public) regex and \
            \(report.skippedUnsupportedRules, privacy: .public) other rules skipped
            """
        )
    }

    private func replaceInstalled(with lists: [WKContentRuleList]) {
        for controller in controllers.allObjects {
            for old in installed { controller.remove(old) }
            for list in lists { controller.add(list) }
        }
        installed = lists
    }

    // MARK: Compile

    @concurrent
    private nonisolated static func identifier(kind: SafariRuleListPlan.Kind, index: Int, json: String) async -> String {
        let digest = SHA256.hash(data: Data(json.utf8))
        let hash = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(identifierPrefix)\(kind.rawValue)-\(index)-v2-\(hash)"
    }

    func compileResilient(
        batch: SafariRuleListPlan,
        json: String,
        identifier: String,
        report: inout ContentBlockingEngineReport
    ) async -> WKContentRuleList? {
        await compilePrepared(
            kind: batch.kind,
            index: batch.index,
            rules: DroppableRules(batch.rules),
            json: DroppableString(json),
            identifier: identifier,
            report: &report
        )
    }

    // `rules` and `json` are the only owners of this batch. The JSON string is
    // released once WebKit has copied it, and the rules are released once the
    // list exists, so a successful compile does not keep both.
    private func compilePrepared(
        kind: SafariRuleListPlan.Kind,
        index: Int,
        rules: DroppableRules,
        json: DroppableString,
        identifier: String,
        report: inout ContentBlockingEngineReport
    ) async -> WKContentRuleList? {
        if let existing = await lookUp(identifier) {
            rules.drop()
            json.value = ""
            return existing
        }

        let first = await compileOwning(identifier: identifier, box: json)
        if let list = first.list {
            rules.drop()
            return list
        }

        let reason = first.error.map { Self.describe($0) } ?? "no list returned"
        Self.logger.error("Rule list \(identifier, privacy: .public) failed to compile: \(reason, privacy: .public)")
        guard Self.isCompileFailure(first.error) else {
            report.note("Rule list \(kind.rawValue) \(index) could not be stored: \(reason)")
            rules.drop()
            return nil
        }

        var attempts = 0
        var indexed = Array(rules.value.enumerated())
        rules.drop()
        let invalid = await invalidIndices(in: indexed, attempts: &attempts)
        await removeList(Self.probeIdentifier)
        guard let invalid else {
            report.note("Rule list \(kind.rawValue) \(index) failed to compile and could not be repaired: \(reason)")
            return nil
        }

        for position in invalid.sorted().prefix(3) {
            let sample = Self.sample(indexed[position].element)
            Self.logger.error("Dropping invalid rule \(position, privacy: .public): \(sample, privacy: .public)")
            report.note("Dropped invalid rule: \(sample)")
        }
        rules.dropped = invalid.sorted()
        report.rulesDroppedAtCompile += invalid.count

        var kept = indexed.filter { !invalid.contains($0.offset) }.map(\.element)
        indexed = []
        guard !kept.isEmpty else { return nil }
        let repairedJSON = DroppableString(await Self.encode(kept))
        kept = []
        // a repaired list cannot stand in for a full list on the next cache miss
        let repairedID = await Self.identifier(kind: kind, index: index, json: repairedJSON.value)
        let repaired = await compileOwning(identifier: repairedID + "-repaired", box: repairedJSON)
        if repaired.list == nil {
            let message = repaired.error.map { Self.describe($0) } ?? "no list returned"
            Self.logger.error("Repaired rule list \(identifier, privacy: .public) still failed: \(message, privacy: .public)")
            report.note("Rule list \(kind.rawValue) \(index) failed after repair: \(message)")
        }
        return repaired.list
    }

    // Splits the failing set until single rules remain; WebKit reports no rule index.
    private func invalidIndices(in rules: [(offset: Int, element: SafariRule)], attempts: inout Int) async -> Set<Int>? {
        if rules.isEmpty { return [] }
        attempts += 1
        if attempts > 400 { return nil }
        let encoded = DroppableString(await Self.encode(rules.map(\.element)))
        let outcome = await compileOwning(identifier: Self.probeIdentifier, box: encoded)
        if outcome.list != nil { return [] }
        guard Self.isCompileFailure(outcome.error) else { return nil }
        if rules.count == 1 { return [rules[0].offset] }
        let middle = rules.count / 2
        guard let left = await invalidIndices(in: Array(rules[..<middle]), attempts: &attempts),
              let right = await invalidIndices(in: Array(rules[middle...]), attempts: &attempts)
        else { return nil }
        return left.union(right)
    }

    private func compile(identifier: String, json: String) async -> (list: WKContentRuleList?, error: Error?) {
        await compileOwning(identifier: identifier, box: DroppableString(json))
    }

    // The string is cleared before this function suspends, so the async frame
    // does not keep a second copy for the whole compile.
    private func compileOwning(identifier: String, box: DroppableString) async -> (list: WKContentRuleList?, error: Error?) {
        await withCheckedContinuation { continuation in
            let payload = box.value
            box.value = ""
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: payload) { list, error in
                continuation.resume(returning: (list, error))
            }
        }
    }

    private func lookUp(_ identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private func lookUpAll(_ identifiers: [String]) async -> [WKContentRuleList]? {
        guard !identifiers.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            var lists = [WKContentRuleList?](repeating: nil, count: identifiers.count)
            var remaining = identifiers.count
            for (index, identifier) in identifiers.enumerated() {
                store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                    if list?.identifier == identifier { lists[index] = list }
                    remaining -= 1
                    if remaining == 0 {
                        let found = lists.compactMap { $0 }
                        continuation.resume(returning: found.count == identifiers.count ? found : nil)
                    }
                }
            }
        }
    }

    private func removeList(_ identifier: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.removeContentRuleList(forIdentifier: identifier) { _ in
                continuation.resume()
            }
        }
    }

    private func availableIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { identifiers in
                continuation.resume(returning: identifiers ?? [])
            }
        }
    }

    private func removeStaleLists(keeping keep: Set<String>, generation mine: Int) async {
        for identifier in await availableIdentifiers() where identifier == Self.legacyIdentifier
            || (identifier.hasPrefix(Self.identifierPrefix) && !keep.contains(identifier)) {
            guard mine == generation else { return }
            await removeList(identifier)
        }
    }

    private static func isCompileFailure(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain == WKErrorDomain && error.code == WKError.Code.contentRuleListStoreCompileFailed.rawValue
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        var parts = [nsError.localizedDescription]
        if let reason = nsError.userInfo[NSLocalizedFailureReasonErrorKey] as? String { parts.append(reason) }
        if let help = nsError.userInfo[NSHelpAnchorErrorKey] as? String { parts.append(help) }
        return parts.joined(separator: ": ")
    }

    private static func sample(_ rule: SafariRule) -> String {
        let text = SafariContentRuleTranslator.json([rule])
        return text.count > 240 ? String(text.prefix(240)) + "..." : text
    }

    @concurrent
    private nonisolated static func translate(
        _ ruleSet: ContentBlockerRuleSet,
        capabilities: SafariRuleCapabilities
    ) async -> (SafariTranslation, SafariContentRuleTranslator.CosmeticCoverage) {
        SafariContentRuleTranslator.translateWithCoverage(ruleSet, capabilities: capabilities)
    }

    @concurrent
    private nonisolated static func plan(_ translation: SafariTranslation, allowlist: Set<String>) async -> SafariRulePlanSet {
        SafariContentRuleTranslator.plan(translation, allowlist: allowlist)
    }

    @concurrent
    private nonisolated static func encode(_ rules: [SafariRule]) async -> String {
        SafariContentRuleTranslator.json(rules)
    }

    // MARK: Capability probe

    // Compiles tiny lists to learn which optional rule features this WebKit accepts.
    private func resolveCapabilities(cached: SafariRuleCapabilities?) async -> SafariRuleCapabilities {
        if let cached = Self.cachedCapabilities ?? cached {
            Self.cachedCapabilities = cached
            return cached
        }

        var features: [(label: String, rule: String)] = []
        for type in ["fetch", "ping", "websocket", "other"] {
            features.append((type, #"{"trigger":{"url-filter":"orbit-probe","resource-type":["\#(type)"]},"action":{"type":"block"}}"#))
        }
        features.append(("load-context", #"{"trigger":{"url-filter":"orbit-probe","resource-type":["document"],"load-context":["top-frame"]},"action":{"type":"block"}}"#))
        features.append(("redirect", #"{"trigger":{"url-filter":"orbit-probe"},"action":{"type":"redirect","redirect":{"url":"data:text/plain,"}}}"#))

        var reliable = true
        var supported = Set<String>()
        let combined = "[" + features.map(\.rule).joined(separator: ",") + "]"
        if await compile(identifier: Self.probeIdentifier, json: combined).list != nil {
            supported = Set(features.map(\.label))
        } else {
            for feature in features {
                let outcome = await compile(identifier: Self.probeIdentifier, json: "[\(feature.rule)]")
                if outcome.list != nil { supported.insert(feature.label) }
                else if !Self.isCompileFailure(outcome.error) { reliable = false }
            }
        }
        await removeList(Self.probeIdentifier)

        var resolved = SafariRuleCapabilities.baseline
        resolved.resourceTypes.formUnion(supported.intersection(["fetch", "ping", "websocket", "other"]))
        resolved.loadContext = supported.contains("load-context")
        resolved.redirect = supported.contains("redirect")
        let unsupported = features.map(\.label).filter { !supported.contains($0) }
        if !unsupported.isEmpty {
            Self.logger.error("WebKit rejected content rule feature(s): \(unsupported.joined(separator: ", "), privacy: .public)")
        }
        if reliable { Self.cachedCapabilities = resolved }
        return resolved
    }
}

// Class storage so a batch's rules or JSON can be released while an async
// frame is still suspended. Assigning "" or [] drops the buffer immediately.
private final class DroppableString {
    var value: String
    init(_ value: String) { self.value = value }
}

private final class DroppableRules {
    var dropped: [Int] = []
    var value: [SafariRule]
    init(_ value: [SafariRule]) { self.value = value }
    func drop() { value = [] }
}

private nonisolated struct RuleListCache: Codable, Sendable {
    let runtime: String
    let capabilities: Capabilities
    let manifest: Manifest?

    struct Capabilities: Codable, Sendable {
        let resourceTypes: Set<String>
        let loadContext: Bool
        let redirect: Bool

        init(_ capabilities: SafariRuleCapabilities) {
            resourceTypes = capabilities.resourceTypes
            loadContext = capabilities.loadContext
            redirect = capabilities.redirect
        }

        var value: SafariRuleCapabilities {
            SafariRuleCapabilities(resourceTypes: resourceTypes, loadContext: loadContext, redirect: redirect)
        }
    }

    struct Stamp: Codable, Sendable, Equatable {
        let signature: String
        let allowlistHash: Data
        let translatorVersion: Int
        let format: UInt32

        init(signature: String, allowlist: Set<String>) {
            self.signature = signature
            let hosts = allowlist.sorted().map { "\($0.utf8.count):\($0)" }.joined()
            allowlistHash = Data(SHA256.hash(data: Data(hosts.utf8)))
            translatorVersion = 1
            format = CompiledFilterListCache.formatVersion
        }
    }

    struct Manifest: Codable, Sendable {
        let stamp: Stamp
        let identifiers: [String]
        let report: Report
        let fallback: [Int]

        var isValid: Bool {
            report.failedRuleLists == 0 && report.ruleLists == identifiers.count &&
                Set(identifiers).count == identifiers.count &&
                identifiers.allSatisfy { $0.hasPrefix(WebKitContentBlocking.identifierPrefix) }
        }
    }

    struct Report: Codable, Sendable {
        let networkRules: Int
        let cosmeticRules: Int
        let ruleLists: Int
        let failedRuleLists: Int
        let rulesDroppedAtCompile: Int
        let skippedRegexRules: Int
        let skippedUnsupportedRules: Int
        let redirectStubs: Int
        let redirectsBlockedInstead: Int
        let parserUnsupportedRules: Int
        let parserInvalidRegexRules: Int
        let messages: [String]

        init(_ report: ContentBlockingEngineReport) {
            networkRules = report.networkRules
            cosmeticRules = report.cosmeticRules
            ruleLists = report.ruleLists
            failedRuleLists = report.failedRuleLists
            rulesDroppedAtCompile = report.rulesDroppedAtCompile
            skippedRegexRules = report.skippedRegexRules
            skippedUnsupportedRules = report.skippedUnsupportedRules
            redirectStubs = report.redirectStubs
            redirectsBlockedInstead = report.redirectsBlockedInstead
            parserUnsupportedRules = report.parserUnsupportedRules
            parserInvalidRegexRules = report.parserInvalidRegexRules
            messages = report.messages
        }

        var value: ContentBlockingEngineReport {
            var report = ContentBlockingEngineReport()
            report.networkRules = networkRules
            report.cosmeticRules = cosmeticRules
            report.ruleLists = ruleLists
            report.failedRuleLists = failedRuleLists
            report.rulesDroppedAtCompile = rulesDroppedAtCompile
            report.skippedRegexRules = skippedRegexRules
            report.skippedUnsupportedRules = skippedUnsupportedRules
            report.redirectStubs = redirectStubs
            report.redirectsBlockedInstead = redirectsBlockedInstead
            report.parserUnsupportedRules = parserUnsupportedRules
            report.parserInvalidRegexRules = parserInvalidRegexRules
            report.messages = messages
            return report
        }
    }

    @concurrent
    nonisolated static func read(at url: URL, runtime: String) async -> Self? {
        guard let data = try? Data(contentsOf: url), data.count > SHA256.Digest.byteCount else { return nil }
        let payload = data.dropFirst(SHA256.Digest.byteCount)
        guard data.prefix(SHA256.Digest.byteCount).elementsEqual(SHA256.hash(data: payload)),
              let cache = try? PropertyListDecoder().decode(Self.self, from: payload),
              cache.runtime == runtime else { return nil }
        return cache
    }

    @concurrent
    nonisolated func write(to url: URL) async {
        do {
            let payload = try PropertyListEncoder().encode(self)
            var data = Data(SHA256.hash(data: payload))
            data.append(payload)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            Logger(subsystem: "com.orbit.browser", category: "WebKitContentBlocking")
                .error("Could not cache WebKit rules: \(error.localizedDescription, privacy: .public)")
        }
    }
}
