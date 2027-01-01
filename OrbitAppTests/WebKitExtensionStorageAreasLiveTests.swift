//  Regression: chrome.storage.sync/managed passed feature detection but failed every call with lastError, silently losing settings for Dark Reader, Vimium, uBlock and Stylus.

import Foundation
import XCTest
@testable import Orbit

@MainActor
final class WebKitExtensionStorageAreasLiveTests: XCTestCase {

    private var tempDirectories: [URL] = []

    override func tearDown() {
        for url in tempDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    private func writeStorageAreasExtension(named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-StorageAreas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tempDirectories.append(directory)

        let manifest = """
        {
          "manifest_version": 3,
          "name": "\(name)",
          "version": "1.0",
          "permissions": ["storage"],
          "background": { "service_worker": "background.js" }
        }
        """
        try manifest.write(to: directory.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let background = """
        function definedAreas() {
          return ['local', 'session', 'sync', 'managed'].filter(function (name) {
            return !!chrome.storage[name];
          }).join(',');
        }

        function done(sendResponse) {
          return function (value) {
            sendResponse(chrome.runtime.lastError ? 'error:' + chrome.runtime.lastError.message : value);
          };
        }

        chrome.runtime.onMessage.addListener(function (message, sender, sendResponse) {
          if (message === 'areas') {
            sendResponse(definedAreas());
            return true;
          }
          if (message === 'sync-write') {
            chrome.storage.sync.set({ orbitSyncMarker: 'orbit-sync-value' }, function () {
              done(sendResponse)('ok');
            });
            return true;
          }
          if (message === 'sync-read') {
            chrome.storage.sync.get(['orbitSyncMarker'], function (result) {
              done(sendResponse)(result.orbitSyncMarker || 'missing');
            });
            return true;
          }
          if (message === 'stalled-read') {
            chrome.storage.local.set({ orbitStalledMarker: 'orbit-stalled-value' }, function () {
              setTimeout(function () {
                chrome.storage.local.get(['orbitStalledMarker'], function (result) {
                  globalThis.stalledAnswer = result.orbitStalledMarker || 'missing';
                  chrome.storage.local.set({ orbitFromCallback: 'written' }, function () {
                    chrome.storage.local.get(['orbitFromCallback'], function (next) {
                      globalThis.stalledAnswer += ',' + (next.orbitFromCallback || 'missing');
                    });
                  });
                });
              }, 1500);
              sendResponse('armed');
            });
            return true;
          }
          if (message === 'stalled-result') {
            setTimeout(function () { sendResponse(String(globalThis.stalledAnswer)); }, 500);
            return true;
          }
          if (message === 'sync-read-local') {
            chrome.storage.local.get(['orbitSyncMarker'], function (result) {
              done(sendResponse)(result.orbitSyncMarker || 'missing');
            });
            return true;
          }
        });
        """
        try background.write(to: directory.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)

        let probe = """
        <!DOCTYPE html>
        <html><head><title>Orbit Storage Areas Probe</title></head>
        <body><script src="probe.js"></script></body></html>
        """
        try probe.write(to: directory.appendingPathComponent("probe.html"), atomically: true, encoding: .utf8)

        let probeScript = """
        var question = new URL(location.href).searchParams.get('ask');
        document.documentElement.setAttribute('data-orbit-page-areas',
          ['local', 'session', 'sync', 'managed'].filter(function (name) {
            return !!chrome.storage[name];
          }).join(','));
        chrome.runtime.sendMessage(question, function (response) {
          document.documentElement.setAttribute('data-orbit-answer',
            chrome.runtime.lastError ? 'error:' + chrome.runtime.lastError.message : String(response));
        });
        """
        try probeScript.write(to: directory.appendingPathComponent("probe.js"), atomically: true, encoding: .utf8)

        return directory
    }

    private static func pollUntil(timeout: Duration = .seconds(15), _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                throw EngineError(code: .engineUnavailable, underlyingDescription: "pollUntil timed out after \(timeout)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Loads the probe page, which asks the worker `question` and puts the answer in the DOM. Returns (worker answer, areas the page itself sees).
    private func ask(_ question: String, extensionID: String, engine: WebKitEngine) async throws -> (answer: String, pageAreas: String) {
        let contents = try await WebKitLiveEngineHost.makeContents(engine: engine)
        defer { contents.close() }
        contents.load(URL(string: "chrome-extension://\(extensionID)/probe.html?ask=\(question)")!)
        try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
        try await Self.pollUntil {
            try await contents.evaluateJavaScript(
                "document.documentElement.getAttribute('data-orbit-answer')"
            ) as? String != nil
        }
        let answer = try await contents.evaluateJavaScript(
            "document.documentElement.getAttribute('data-orbit-answer')"
        ) as? String ?? ""
        let pageAreas = try await contents.evaluateJavaScript(
            "document.documentElement.getAttribute('data-orbit-page-areas')"
        ) as? String ?? ""
        return (answer, pageAreas)
    }

    func testEveryStorageAreaTheSchemaDefinesIsPresentInBothTheServiceWorkerAndAnExtensionPage() throws {
        try WebKitLiveEngineHost.runLive {
            let engine = await WebKitLiveEngineHost.sharedEngine()
            let directory = try self.writeStorageAreasExtension(named: "Orbit Storage Areas Reflection Test")
            let loaded = try await engine.loadExtension(at: directory, session: engine.defaultSession)
            defer { engine.unloadExtension(id: loaded.id, session: engine.defaultSession) }

            let (workerAreas, pageAreas) = try await self.ask("areas", extensionID: loaded.id, engine: engine)
            XCTAssertEqual(
                workerAreas, "local,session,sync,managed",
                "the MV3 service worker does not see every storage area the schema defines -- an extension feature-detecting one of these gets the wrong answer"
            )
            XCTAssertEqual(
                pageAreas, "local,session,sync,managed",
                "a privileged extension page does not see every storage area the schema defines"
            )
        }
    }

    func testChromeStorageSyncWritesAndReadsBackFromTheServiceWorkerAndSurvivesAnUnloadAndReload() throws {
        try WebKitLiveEngineHost.runLive {
            let engine = await WebKitLiveEngineHost.sharedEngine()
            let directory = try self.writeStorageAreasExtension(named: "Orbit Storage Sync Round Trip Test")
            let firstLoad = try await engine.loadExtension(at: directory, session: engine.defaultSession)

            let write = try await self.ask("sync-write", extensionID: firstLoad.id, engine: engine)
            XCTAssertEqual(
                write.answer, "ok",
                "chrome.storage.sync.set failed -- this is the exact failure that silently loses Dark Reader's, Vimium's and Stylus's settings"
            )

            let read = try await self.ask("sync-read", extensionID: firstLoad.id, engine: engine)
            XCTAssertEqual(read.answer, "orbit-sync-value", "chrome.storage.sync.get did not return what set() had just written")

            // Distinct from local, not an alias for it: a key written to sync must not show up in local.
            let localRead = try await self.ask("sync-read-local", extensionID: firstLoad.id, engine: engine)
            XCTAssertEqual(
                localRead.answer, "missing",
                "the sync area is writing into the local store -- the two areas are supposed to be separate backing stores"
            )

            // Unload and reload the same directory: same id, and the value must still be there, making this a durable area, not an in-memory one.
            engine.unloadExtension(id: firstLoad.id, session: engine.defaultSession)
            let secondLoad = try await engine.loadExtension(at: directory, session: engine.defaultSession)
            defer { engine.unloadExtension(id: secondLoad.id, session: engine.defaultSession) }
            XCTAssertEqual(secondLoad.id, firstLoad.id)

            let readAgain = try await self.ask("sync-read", extensionID: secondLoad.id, engine: engine)
            XCTAssertEqual(
                readAgain.answer, "orbit-sync-value",
                "a chrome.storage.sync value did not survive the extension being unloaded and reloaded -- the area is not persistent"
            )
        }
    }

    func testAReadMadeWhileTheAppIsStalledStillAnswersWithWhatWasSaved() throws {
        try WebKitLiveEngineHost.runLive {
            let engine = await WebKitLiveEngineHost.sharedEngine()
            let directory = try self.writeStorageAreasExtension(named: "Orbit Storage Stalled Read Test")
            let loaded = try await engine.loadExtension(at: directory, session: engine.defaultSession)
            defer { engine.unloadExtension(id: loaded.id, session: engine.defaultSession) }

            let armed = try await self.ask("stalled-read", extensionID: loaded.id, engine: engine)
            XCTAssertEqual(armed.answer, "armed")
            Self.stallMainThread(seconds: 4)
            let result = try await self.ask("stalled-result", extensionID: loaded.id, engine: engine)
            XCTAssertEqual(result.answer, "orbit-stalled-value,written")
        }
    }

    private static func stallMainThread(seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
