import Foundation
import WebKit

/// WebKit files its default stores under the bundle identifier, which a test host and a development build share with the installed app.
@MainActor
enum WebKitEngineStores {

    static func usesDefaultStores(_ storage: EngineStorage, scope: OrbitRuntimeScope) -> Bool {
        guard scope.isProduction, case .persistent = storage else { return false }
        return true
    }

    static func extensionConfiguration(
        for storage: EngineStorage,
        scope: OrbitRuntimeScope = .current
    ) -> WKWebExtensionController.Configuration {
        guard !usesDefaultStores(storage, scope: scope) else { return .default() }
        let identifier = WebKitDataStoreIdentifiers.derivedIdentifier(for: "extensions", scope: scope.isProduction ? .test : scope)
        let configuration = WKWebExtensionController.Configuration(identifier: identifier)
        configuration.defaultWebsiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        return configuration
    }

    static func ruleLists(for storage: EngineStorage, scope: OrbitRuntimeScope = .current) -> WKContentRuleListStore {
        guard !usesDefaultStores(storage, scope: scope) else { return .default() }
        let directory = EngineStorageDirectory.resolvedDirectory(for: storage)
            .appendingPathComponent("ContentRuleLists", isDirectory: true)
        guard let store = WKContentRuleListStore(url: directory) else {
            fatalError("could not open a private rule list store at \(directory.path)")
        }
        return store
    }
}
