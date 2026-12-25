import WebKit
import XCTest
@testable import Orbit

@MainActor
final class WebKitEngineStoresTests: XCTestCase {

    func testOnlyTheProductionProfileUsesTheDefaultStores() {
        XCTAssertTrue(WebKitEngineStores.usesDefaultStores(.persistent, scope: .production))
        for scope in [OrbitRuntimeScope.development, .test] {
            for storage in [EngineStorage.persistent, .ephemeral, .isolated] {
                XCTAssertFalse(WebKitEngineStores.usesDefaultStores(storage, scope: scope), "\(storage) in \(scope)")
            }
        }
        XCTAssertFalse(WebKitEngineStores.usesDefaultStores(.isolated, scope: .production))
        XCTAssertFalse(WebKitEngineStores.usesDefaultStores(.ephemeral, scope: .production))
    }

    func testTheInstalledAppKeepsTheExtensionStorageItAlwaysHad() {
        let installed = WebKitEngineStores.extensionConfiguration(for: .persistent, scope: .production)
        XCTAssertTrue(installed.isPersistent)
        XCTAssertNil(installed.identifier, "an identifier would move every extension's saved data")
    }

    func testTestAndDevelopmentRunsKeepExtensionDataApartFromTheInstalledAppAndEachOther() {
        let test = WebKitEngineStores.extensionConfiguration(for: .isolated, scope: .test)
        let development = WebKitEngineStores.extensionConfiguration(for: .persistent, scope: .development)
        XCTAssertNotNil(test.identifier)
        XCTAssertNotNil(development.identifier)
        XCTAssertNotEqual(test.identifier, development.identifier)
        XCTAssertEqual(test.defaultWebsiteDataStore.identifier, test.identifier)
        XCTAssertEqual(development.defaultWebsiteDataStore.identifier, development.identifier)
    }

    func testAnEngineInThisProcessNeverOpensTheInstalledAppsStores() {
        for storage in [EngineStorage.persistent, .isolated] {
            let engine = WebKitEngine(storage: storage)
            XCTAssertNotNil(engine.extensionController.configuration.identifier)
            XCTAssertFalse(WebKitEngineStores.ruleLists(for: storage) === WKContentRuleListStore.default())
        }
    }
}
