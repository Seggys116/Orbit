import Foundation
import OSLog
import WebKit

@MainActor
final class WebKitSession: EngineSession {
    let identifier: String
    let isPersistent: Bool
    let storageURL: URL?
    private(set) var dataStore: WKWebsiteDataStore
    /// An explicit override; nil means each web view sends its own default identity.
    private(set) var userAgent: String?
    private let attachedViews = NSHashTable<WKWebView>.weakObjects()
    /// Sites with connections a certificate exception let WebKit open. It may hold one open and never ask about it again.
    var openedOnException: [String: OpenedOnException] = [:]
    var openedWithOutdatedEncryption = Set<String>()

    // nil for a non-persistent session: its decisions live and die in memory.
    let contentSettingsFileURL: URL?

    private var settings: [String: ContentSetting]

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "WebKitSession")

    // The production engine passes a nil storageURL, so decisions land in the process data root.
    init(identifier: String, persistent: Bool, storageURL: URL?, settingsDirectory: URL? = nil) {
        self.identifier = identifier
        self.isPersistent = persistent
        self.storageURL = storageURL
        if persistent {
            self.dataStore = WKWebsiteDataStore(forIdentifier: Self.dataStoreIdentifier(for: identifier))
            let directory = settingsDirectory
                ?? storageURL?.appendingPathComponent("ContentSettings", isDirectory: true)
                ?? OrbitDataRoot.processDefault.contentSettings
            let file = directory.appendingPathComponent(Self.settingsFileName(for: identifier), isDirectory: false)
            self.contentSettingsFileURL = file
            self.settings = Self.loadSettings(from: file)
        } else {
            self.dataStore = .nonPersistent()
            self.contentSettingsFileURL = nil
            self.settings = [:]
        }
    }

    // An empty string clears the override.
    func setUserAgent(_ userAgent: String) {
        self.userAgent = userAgent.isEmpty ? nil : userAgent
        for view in attachedViews.allObjects { view.customUserAgent = self.userAgent }
    }

    // Web views join here so a later override reaches them too.
    func attach(_ view: WKWebView) {
        attachedViews.add(view)
        view.customUserAgent = userAgent
        WebKitNotificationPresenter.shared.install(on: dataStore) { [weak self] origin in
            self?.activateTab(showing: origin)
        }
    }

    // A clicked notification brings forward a tab on the origin that posted it.
    private func activateTab(showing origin: String) {
        let target = URL(string: origin)
        let match = attachedViews.allObjects.compactMap { $0 as? OrbitWebView }.first { view in
            guard let url = view.url, let target else { return false }
            return url.scheme == target.scheme && url.host() == target.host() && url.port == target.port
        }
        guard let contents = match?.menuOwner else { return }
        contents.delegate?.webContentsDidRequestActivation(contents)
    }

    /// document.cookie changes the store without going through chrome.cookies.set.
    var onCookieChanged: (@MainActor (HTTPCookie, Bool) -> Void)?
    private struct CookieSnapshot {
        let cookie: HTTPCookie
        let value: String
        let expiry: Date?
        let secure: Bool
        let httpOnly: Bool
        let sessionOnly: Bool
        let sameSite: HTTPCookieStringPolicy?

        init(_ cookie: HTTPCookie) {
            self.cookie = cookie
            value = cookie.value
            expiry = cookie.expiresDate
            secure = cookie.isSecure
            httpOnly = cookie.isHTTPOnly
            sessionOnly = cookie.isSessionOnly
            sameSite = cookie.sameSitePolicy
        }

        func matches(_ other: CookieSnapshot) -> Bool {
            value == other.value && expiry == other.expiry && secure == other.secure &&
                httpOnly == other.httpOnly && sessionOnly == other.sessionOnly && sameSite == other.sameSite
        }
    }

    private var knownCookies: [String: [CookieSnapshot]] = [:]
    /// The page's script and the store sweep both see a `document.cookie` write; whichever comes second is dropped.
    private var unpairedCookieReports: [String: (fromPage: Bool, at: ContinuousClock.Instant)] = [:]
    private static let cookieEchoWindow: Duration = .seconds(2)
    private var cookieObserver: CookieStoreObserver?
    private var cookieWatchStarted = false
    private var cookieWatchGeneration = 0
    private var cookieFetchInFlight = false
    private var cookieFetchDirty = false

    // each change report costs a read of the whole store, so this runs only while an extension can hold chrome.cookies
    func startWatchingCookies() {
        guard !cookieWatchStarted else { return }
        cookieWatchStarted = true
        cookieWatchGeneration += 1
        let generation = cookieWatchGeneration
        let store = dataStore.httpCookieStore
        store.getAllCookies { [weak self] cookies in
            Task { @MainActor in
                guard let self, self.cookieWatchGeneration == generation, self.cookieWatchStarted else { return }
                self.knownCookies = Self.snapshots(cookies)
                let observer = CookieStoreObserver(session: self)
                self.cookieObserver = observer
                store.add(observer)
            }
        }
    }

    func stopWatchingCookies() {
        guard cookieWatchStarted else { return }
        cookieWatchStarted = false
        cookieWatchGeneration += 1
        cookieFetchInFlight = false
        cookieFetchDirty = false
        if let observer = cookieObserver { dataStore.httpCookieStore.remove(observer) }
        cookieObserver = nil
        knownCookies = [:]
        unpairedCookieReports = [:]
    }

    // only notifications received during a read or its cooldown require another sweep
    fileprivate func cookiesMayHaveChanged() {
        guard cookieWatchStarted else { return }
        guard !cookieFetchInFlight else {
            cookieFetchDirty = true
            return
        }
        cookieFetchInFlight = true
        let generation = cookieWatchGeneration
        dataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            Task { @MainActor in
                guard let self, self.cookieWatchGeneration == generation else { return }
                self.noteCookies(cookies)
                try? await Task.sleep(for: Self.cookieReadSpacing)
                guard self.cookieWatchGeneration == generation else { return }
                self.cookieFetchInFlight = false
                if self.cookieFetchDirty {
                    self.cookieFetchDirty = false
                    self.cookiesMayHaveChanged()
                }
            }
        }
    }

    static let cookieReadSpacing: Duration = .milliseconds(250)

    @discardableResult
    fileprivate func noteCookies(_ cookies: [HTTPCookie]) -> Bool {
        var changed = false
        let next = Self.snapshots(cookies)
        for (key, held) in next {
            let known = knownCookies[key] ?? []
            for snapshot in held where !known.contains(where: snapshot.matches) {
                changed = true
                reportCookie(snapshot.cookie, removed: false, fromPage: false)
            }
        }
        for (key, held) in knownCookies where next[key] == nil {
            guard let gone = held.last else { continue }
            changed = true
            reportCookie(gone.cookie, removed: true, fromPage: false)
        }
        knownCookies = next
        return changed
    }

    // one key can hold several cookies and the store lists them in no fixed order, so each is compared with all of them
    private static func snapshots(_ cookies: [HTTPCookie]) -> [String: [CookieSnapshot]] {
        groupCookies(cookies).mapValues { $0.map(CookieSnapshot.init) }
    }

    private static func groupCookies(_ cookies: [HTTPCookie]) -> [String: [HTTPCookie]] {
        var result = [String: [HTTPCookie]](minimumCapacity: cookies.count)
        for cookie in cookies { result[cookieKey(cookie), default: []].append(cookie) }
        return result
    }

    /// A `document.cookie` write, as the page's own script saw it.
    func notePageCookieWrite(_ cookie: HTTPCookie) {
        // an expiry in the past is a removal, which only the sweep can tell
        if cookieWatchStarted, let expires = cookie.expiresDate, expires <= Date() { return }
        reportCookie(cookie, removed: false, fromPage: true)
    }

    private func reportCookie(_ cookie: HTTPCookie, removed: Bool, fromPage: Bool) {
        if !removed {
            let now = ContinuousClock.now
            // the script and the store disagree on the leading dot and the default path
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let key = "\(cookie.name)|\(domain)|\(cookie.value)"
            if let earlier = unpairedCookieReports[key], earlier.fromPage != fromPage, now - earlier.at < Self.cookieEchoWindow {
                unpairedCookieReports[key] = nil
                return
            }
            if unpairedCookieReports.count >= 512 {
                unpairedCookieReports = unpairedCookieReports.filter { now - $0.value.at < Self.cookieEchoWindow }
            }
            unpairedCookieReports[key] = (fromPage, now)
        }
        onCookieChanged?(cookie, removed)
    }

    private static func cookieKey(_ cookie: HTTPCookie) -> String {
        "\(cookie.name)|\(cookie.domain)|\(cookie.path)"
    }

    /// Cookies keyed for change detection. WebKit's store can hold several cookies that share a name,
    /// domain and path and differ only in attributes such as SameSite or partition, so a repeated key is
    /// ordinary data. This once used `Dictionary(uniqueKeysWithValues:)`, which traps on a repeated key and
    /// crashed the app at launch for any profile whose store held such a pair.
    static func indexCookies(_ cookies: [HTTPCookie]) -> [String: HTTPCookie] {
        groupCookies(cookies).compactMapValues(\.last)
    }

    func cookies(for url: URL) async -> [HTTPCookie] {
        let all = await dataStore.httpCookieStore.allCookies()
        return all.filter { Self.cookie($0, matches: url) }
    }

    /// Every cookie whose domain belongs to the registrable domain `site`, subdomains included.
    func cookies(forSite site: String) async -> [HTTPCookie] {
        await dataStore.httpCookieStore.allCookies().filter {
            let domain = $0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return SiteIdentity.registrableDomain(ofHost: domain) == site
        }
    }

    func deleteCookies(for url: URL) async {
        let matching = await cookies(for: url)
        for cookie in matching {
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
    }

    func setCookies(_ cookies: [EngineCookie]) async -> Int {
        var accepted = 0
        for cookie in cookies {
            guard let http = Self.httpCookie(from: cookie) else { continue }
            await dataStore.httpCookieStore.setCookie(http)
            accepted += 1
        }
        return accepted
    }

    func contentSetting(_ kind: PermissionKind, for url: URL) -> ContentSetting {
        guard let origin = ContentSettingOrigin.normalize(url) else { return .unsupported }
        return settings[Self.key(kind, origin)] ?? .ask
    }

    func setContentSetting(_ setting: ContentSetting, for kind: PermissionKind, url: URL) {
        guard let origin = ContentSettingOrigin.normalize(url) else { return }
        let key = Self.key(kind, origin)
        if setting == .ask {
            settings.removeValue(forKey: key)
        } else {
            settings[key] = setting
        }
        _ = persistSettings()
    }

    /// False when the stored decisions could not be removed from disk.
    @discardableResult
    func clearContentSettings() -> Bool {
        settings.removeAll()
        return persistSettings()
    }

    // `.cookies` is the whole cookies-and-site-data scope, not cookies alone.
    static func dataTypes(for scope: BrowsingDataScope) -> Set<String> {
        var types = Set<String>()
        if scope.contains(.cookies) {
            types.formUnion([
                WKWebsiteDataTypeCookies,
                WKWebsiteDataTypeLocalStorage,
                WKWebsiteDataTypeSessionStorage,
                WKWebsiteDataTypeIndexedDBDatabases,
                WKWebsiteDataTypeServiceWorkerRegistrations,
                WKWebsiteDataTypeWebSQLDatabases,
                WKWebsiteDataTypeFileSystem,
                WKWebsiteDataTypeHashSalt,
                WKWebsiteDataTypeMediaKeys,
                WKWebsiteDataTypeSearchFieldRecentSearches,
            ])
        }
        if scope.contains(.cache) {
            types.formUnion([
                WKWebsiteDataTypeDiskCache,
                WKWebsiteDataTypeMemoryCache,
                WKWebsiteDataTypeFetchCache,
            ])
        }
        return types
    }

    func clear(_ scope: BrowsingDataScope, since: Date?) async {
        await removeData(ofTypes: Self.dataTypes(for: scope), since: since)
    }

    /// Drops the HTTP, memory and fetch caches for the site of `url` only, matched by registrable domain so subdomains go with it. Cookies, storage and other sites' caches are untouched.
    func clearCache(forSiteOf url: URL) async {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return }
        let site = SiteIdentity.registrableDomain(ofHost: host)
        let types = Self.dataTypes(for: .cache)
        let records: [WKWebsiteDataRecord] = await withCheckedContinuation { continuation in
            dataStore.fetchDataRecords(ofTypes: types) { continuation.resume(returning: $0) }
        }
        let matching = records.filter { Self.record($0, belongsToSite: site, host: host) }
        guard !matching.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            dataStore.removeData(ofTypes: types, for: matching) { continuation.resume() }
        }
    }

    // WebKit names a record by the registrable domain for most types and by the full host for some, so both forms are accepted.
    private static func record(_ record: WKWebsiteDataRecord, belongsToSite site: String, host: String) -> Bool {
        let name = record.displayName.lowercased()
        return name == site || name == host || name.hasSuffix("." + site) || host.hasSuffix("." + name)
    }

    // Every type this OS knows, including ones no scope names.
    func clearAllWebsiteData() async {
        await removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), since: nil)
    }

    // WebKit refuses while a web view still uses the store, so callers release tabs first.
    // The store is released and recreated under the same identifier so later web views get a fresh one.
    // It is not recreated until removal ends: a live instance makes WebKit report "in use" forever.
    func removePersistentDataStore(recreating: Bool = true) async -> Bool {
        guard isPersistent else { return true }
        let uuid = Self.dataStoreIdentifier(for: identifier)
        dataStore = .nonPersistent()
        var removed = false
        // The web process drops a closed view's store asynchronously, so "in use" may clear shortly.
        for attempt in 0..<Self.removeAttempts {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: uuid)
                removed = true
                break
            } catch {
                let inUse = Self.isDataStoreInUse(error)
                if inUse, attempt + 1 < Self.removeAttempts {
                    try? await Task.sleep(for: Self.removeRetryDelay)
                    continue
                }
                Self.logger.error("could not remove data store for \(self.identifier, privacy: .public): \(String(describing: error), privacy: .public)")
                break
            }
        }
        if recreating {
            dataStore = WKWebsiteDataStore(forIdentifier: uuid)
        }
        return removed
    }

    private static let removeAttempts = 21
    private static let removeRetryDelay = Duration.milliseconds(100)

    private static func isDataStoreInUse(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "WKWebSiteDataStore" && nsError.code == 1
    }

    private func removeData(ofTypes types: Set<String>, since: Date?) async {
        guard !types.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            dataStore.removeData(ofTypes: types, modifiedSince: since ?? .distantPast) {
                continuation.resume()
            }
        }
    }

    // MARK: - Content settings persistence

    private struct StoredSettings: Codable {
        var version = 1
        var settings: [String: ContentSetting]
    }

    static func settingsFileName(for identifier: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let encoded = identifier.addingPercentEncoding(withAllowedCharacters: allowed) ?? UUID().uuidString
        return "\(encoded).json"
    }

    private static func loadSettings(from file: URL) -> [String: ContentSetting] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        guard let stored = try? JSONDecoder().decode(StoredSettings.self, from: data) else {
            logger.error("ignoring unreadable content settings at \(file.path, privacy: .public)")
            return [:]
        }
        return stored.settings.filter { $0.value != .ask && $0.value != .unsupported }
    }

    // An empty set removes the file rather than leaving an empty document behind.
    private func persistSettings() -> Bool {
        guard let file = contentSettingsFileURL else { return true }
        let manager = FileManager.default
        if settings.isEmpty {
            guard manager.fileExists(atPath: file.path) else { return true }
            do {
                try manager.removeItem(at: file)
                return true
            } catch {
                Self.logger.error("could not remove content settings: \(String(describing: error), privacy: .public)")
                return false
            }
        }
        do {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(StoredSettings(settings: settings)).write(to: file, options: .atomic)
            return true
        } catch {
            Self.logger.error("could not write content settings: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private static func key(_ kind: PermissionKind, _ origin: URL) -> String {
        "\(kind.rawValue) \(origin.absoluteString)"
    }

    static func dataStoreIdentifier(for identifier: String) -> UUID {
        WebKitDataStoreIdentifiers.shared.identifier(for: identifier)
    }

    private static func cookie(_ cookie: HTTPCookie, matches url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard host == domain || host.hasSuffix("." + domain) else { return false }
        if cookie.isSecure, url.scheme?.lowercased() != "https" { return false }
        let path = url.path.isEmpty ? "/" : url.path
        return path.hasPrefix(cookie.path)
    }

    private static func httpCookie(from cookie: EngineCookie) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: cookie.name,
            .value: cookie.value,
            .domain: cookie.domain,
            .path: cookie.path.isEmpty ? "/" : cookie.path,
        ]
        if cookie.isSecure { properties[.secure] = "TRUE" }
        if let expiresAt = cookie.expiresAt { properties[.expires] = expiresAt }
        switch cookie.sameSite {
        case .none: properties[.sameSitePolicy] = HTTPCookieStringPolicy(rawValue: "none")
        case .lax: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
        case .strict: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
        case .unspecified: break
        }
        return HTTPCookie(properties: properties)
    }
}

private final class CookieStoreObserver: NSObject, WKHTTPCookieStoreObserver {
    weak var session: WebKitSession?

    init(session: WebKitSession) {
        self.session = session
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in
            self?.session?.cookiesMayHaveChanged()
        }
    }
}
