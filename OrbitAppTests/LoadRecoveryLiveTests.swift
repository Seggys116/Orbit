import Foundation
import WebKit
import XCTest
@testable import Orbit

@MainActor
final class LoadRecoveryLiveTests: LiveEnvironmentTestCase {
    private var server: LiveHTTPTestServer!
    private var spaceID: SpaceID!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let form = "<!doctype html><title>form</title><form id=f method=post action=/target><input name=a value=1></form>"
        server = try LiveHTTPTestServer(routes: [
            "/form": .init(contentType: "text/html", body: form),
            "/target": .init(contentType: "text/html", body: "<!doctype html><title>target</title>target"),
        ])
        let profileID = env.createDefaultProfileIfNeeded()
        spaceID = env.createSpace(name: "Recovery", icon: "circle", iconIsEmoji: false, theme: SpaceTheme(), profileID: profileID)
        env.selectSpace(spaceID)
    }

    override func tearDownWithError() throws {
        server.stop()
        server = nil
        try super.tearDownWithError()
    }

    private var methods: [String] { server.requestLog.all.filter { $0.path == "/target" }.map(\.method) }

    private func waitUntil(_ what: String, timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw EngineError(code: .engineUnavailable, underlyingDescription: "never happened: \(what); target was asked for \(methods)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func openForm() async throws -> WebKitWebContents {
        env._test_engineOverride = await WebKitLiveEngineHost.sharedEngine()
        let tabID = env.openTab(url: server.baseURL.appendingPathComponent("form"), in: spaceID)
        try await waitUntil("the form loads") { env.webContents[tabID]?.navigationState.title == "form" }
        return try XCTUnwrap(env.webContents[tabID] as? WebKitWebContents)
    }

    func testAPageTheServerHungUpOnLoadsWithoutAnErrorPage() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await self.openForm()
            self.server.dropNext(1, at: "/target")
            contents.load(self.server.baseURL.appendingPathComponent("target"))
            try await self.waitUntil("the page loads after all") { contents.navigationState.title == "target" }
            XCTAssertEqual(self.methods, ["GET", "GET"])
        }
    }

    func testGoingBackToAPageTheServerHungUpOnKeepsThePagesAhead() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            self.server.setRoute(.init(
                contentType: "text/html", body: "<!doctype html><title>target</title><script>onunload = function () {}</script>",
                extraHeaders: ["Cache-Control": "no-store"]
            ), at: "/target")
            let contents = try await self.openForm()
            contents.webView.configuration.preferences.setValue(false, forKey: "usesPageCache")
            contents.load(self.server.baseURL.appendingPathComponent("target"))
            try await self.waitUntil("the first page loads") { contents.navigationState.title == "target" && !contents.navigationState.isLoading }
            contents.load(self.server.baseURL.appendingPathComponent("form"))
            try await self.waitUntil("the second page loads") { contents.navigationState.title == "form" && !contents.navigationState.isLoading }
            let asked = self.methods.count

            self.server.dropNext(50, at: "/target")
            contents.goBack()
            try await self.waitUntil("going back fails") { self.methods.count > asked && !contents.navigationState.isLoading }
            self.server.dropNext(0, at: "/target")
            LoadRecovery.shared.connected()
            try await self.waitUntil("the first page comes back") { contents.navigationState.title == "target" && !contents.navigationState.isLoading }

            XCTAssertEqual(contents.webView.backForwardList.forwardItem?.url.lastPathComponent, "form")
            XCTAssertEqual(contents.webView.backForwardList.backList.count, 1)
        }
    }

    func testAFormSentWhileARestoredPageIsLoadingIsNotSentTwice() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await self.openForm()
            let saved = try XCTUnwrap(contents.captureSessionState())
            self.server.setRoute(.init(
                contentType: "text/html",
                body: "<!doctype html><title>slow</title><form id=f method=post action=/target><input name=a value=1></form><img src=/hang>",
                extraHeaders: ["Cache-Control": "no-store"]
            ), at: "/form")
            self.server.setRoute(.init(contentType: "image/png", data: Data(count: 8), throttle: (chunkSize: 1, delay: 5)), at: "/hang")
            XCTAssertTrue(contents.restoreSessionState(saved))
            contents.reloadOnceRestored()
            try await self.waitUntil("the restored page shows its form") {
                contents.navigationState.isLoading && contents.webView.title?.isEmpty == false
            }
            _ = try? await contents.evaluateJavaScript("document.getElementById('f').submit()", inIsolatedWorld: false)
            try await self.waitUntil("the form's answer") { contents.navigationState.title == "target" && !contents.navigationState.isLoading }
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(self.methods, ["POST"])
        }
    }

    func testAWarmedPageWhoseServerIsDownIsLetGoAndTheClickLoadsIt() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            _ = try await self.openForm()
            let url = self.server.baseURL.appendingPathComponent("target")
            let tabID = self.env.store.openTab(url: url, in: self.spaceID, activate: false)
            self.server.dropNext(50, at: "/target")
            XCTAssertTrue(self.env.warmTab(tabID))
            try await self.waitUntil("the failed page is let go") { self.env.webContents[tabID] == nil }
            XCTAssertNil(self.env.tabErrors[tabID])
            self.server.dropNext(0, at: "/target")
            self.env.activateTab(tabID)
            try await self.waitUntil("the click loads it") { self.env.webContents[tabID]?.navigationState.title == "target" }
        }
    }

    func testWarmingAFavoriteThatWanderedOffLoadsItsOwnAddress() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await self.openForm()
            let saved = try XCTUnwrap(contents.captureSessionState())
            let own = self.server.baseURL.appendingPathComponent("target")
            let favorite = Favorite(url: own, title: "Own")
            let index = try XCTUnwrap(self.env.store.state.spaces.firstIndex { $0.id == self.spaceID })
            self.env.store.state.spaces[index].favorites.append(favorite)
            let tabID = self.env.store.openTab(url: self.server.baseURL.appendingPathComponent("form"), in: self.spaceID, activate: false)
            self.env.store.bindLiveTab(tabID, toFavorite: favorite.id, in: self.spaceID)
            self.env.keepSessionState(.init(data: saved, capturedAt: Date(), pageFailed: false), for: tabID)
            XCTAssertTrue(self.env.warmTab(tabID))
            try await self.waitUntil("the favorite's own page") { self.env.webContents[tabID]?.navigationState.title == "target" }
        }
    }

    func testAFormTheServerHungUpOnIsNotSentAgain() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await self.openForm()
            self.server.dropNext(5, at: "/target")
            _ = try? await contents.evaluateJavaScript("document.getElementById('f').submit()")
            try await self.waitUntil("the form is sent") { !self.methods.isEmpty }
            try await self.waitUntil("the load ends") { !contents.navigationState.isLoading }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(self.methods, ["POST"])
        }
    }

    func testRetryingAPageAtAFormsAddressAsksForThePageAndNeverResendsTheForm() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await self.openForm()
            _ = try? await contents.evaluateJavaScript("document.getElementById('f').submit()")
            try await self.waitUntil("the form's answer shows") { contents.navigationState.title == "target" && !contents.navigationState.isLoading }
            self.server.dropNext(1, at: "/target")
            _ = try? await contents.evaluateJavaScript("location.assign('/target')")
            try await self.waitUntil("the page is asked for again") { self.methods.count >= 3 }
            XCTAssertEqual(self.methods, ["POST", "GET", "GET"])
        }
    }
}
