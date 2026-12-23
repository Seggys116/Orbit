// drives the metadata panel against real webkit: known tags, a fetched og:image, a live head change.

import AppKit
import ImageIO
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class OrbitInspectMetadataLiveTests: XCTestCase {
    private func waitUntil(
        _ description: String, timeout: Duration = .seconds(10), _ predicate: () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out waiting for: \(description)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// a real png of one flat color, so imageio has genuine pixels to measure.
    private func pngData(width: Int, height: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    private func fixturePage(base: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>Live metadata fixture page</title>
        <meta name="description" content="Short description.">
        <meta property="og:title" content="Fixture OG title">
        <meta property="og:title" content="Duplicate OG title">
        <meta property="og:image" content="\(base)/og.png">
        <meta name="twitter:card" content="summary_large_image">
        <link rel="canonical" href="\(base)/">
        <script type="application/ld+json">{"@type": "Article", "headline": "Fixture"}</script>
        </head><body><h1>Fixture heading</h1><p>This is the first paragraph on the fixture page, long enough to count.</p></body></html>
        """
    }

    func testMetadataPanelReadsTheHeadFetchesTheImageAnonymouslyAndFollowsChanges() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let png = self.pngData(width: 600, height: 315)
            let server = try LiveHTTPTestServer(routes: [
                "/og.png": .init(contentType: "image/png", data: png, supportsRangeRequests: true),
            ])
            let base = server.baseURL.absoluteString
            let imageURL = base + "/og.png"
            server.setRoute(
                .init(contentType: "text/html; charset=utf-8", body: self.fixturePage(base: base), extraHeaders: ["Set-Cookie": "sid=secret; Path=/"]),
                at: "/"
            )
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer {
                server.stop()
                window.orderOut(nil)
                contents.close()
            }

            let session = OrbitDevToolsStore.shared.ensureSession(for: contents)
            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            OrbitDevToolsStore.shared.open(contents, panel: .metadata, inspectAt: nil, armPicker: false)
            session.select(panel: .metadata)
            let model = session.metadata

            try await self.waitUntil("the head snapshot") { model.snapshot != nil }
            let snapshot = try XCTUnwrap(model.snapshot)
            XCTAssertEqual(snapshot.title, "Live metadata fixture page")
            XCTAssertEqual(snapshot.titleCount, 1)
            XCTAssertEqual(snapshot.url, base + "/")
            XCTAssertEqual(snapshot.lang, "en")
            XCTAssertEqual(snapshot.characterSet.lowercased(), "utf-8")
            XCTAssertTrue(snapshot.hasDoctype)
            XCTAssertEqual(snapshot.tags("og:title").map(\.content), ["Fixture OG title", "Duplicate OG title"], "duplicates stay, in page order")
            XCTAssertEqual(snapshot.content(of: "og:image"), imageURL)
            XCTAssertEqual(snapshot.links.first { $0.hasRel("canonical") }?.href, base + "/")
            XCTAssertEqual(snapshot.headings, ["Fixture heading"])
            XCTAssertTrue(snapshot.firstParagraph.contains("first paragraph"), snapshot.firstParagraph)
            XCTAssertEqual(snapshot.jsonLD.count, 1)
            XCTAssertFalse(snapshot.jsonLD[0].truncated)
            XCTAssertFalse(model.tagRows.isEmpty)
            XCTAssertEqual(model.cards?.google.title?.value, "Live metadata fixture page")
            XCTAssertEqual(model.cards?.openGraph.title?.value, "Fixture OG title")

            try await self.waitUntil("the og:image fetch", timeout: .seconds(15)) { model.images[imageURL] != nil }
            let info = try XCTUnwrap(model.images[imageURL])
            XCTAssertTrue(info.isReachable, "status \(info.status), error \(info.error ?? "none")")
            XCTAssertEqual(info.contentType, "image/png")
            XCTAssertEqual(info.width, 600)
            XCTAssertEqual(info.height, 315)
            XCTAssertEqual(info.bytes, png.count, "the full size comes from Content-Range of the ranged read")

            let imageRequests = server.requestLog.all.filter { $0.path == "/og.png" }
            XCTAssertTrue(imageRequests.contains { $0.method == "HEAD" }, "a HEAD comes first: \(imageRequests.map(\.method))")
            let ranged = try XCTUnwrap(imageRequests.first { $0.method == "GET" && $0.headers["range"] != nil }, "then a ranged GET; the thumbnail loader reads the whole file separately: \(imageRequests.map { "\($0.method) \($0.headers["range"] ?? "-")" })")
            XCTAssertEqual(ranged.headers["range"], "bytes=0-65535")
            XCTAssertTrue(imageRequests.allSatisfy { $0.headers["cookie"] == nil }, "a crawler is anonymous: \(imageRequests.map(\.headers))")

            try await self.waitUntil("image findings") { model.issues.contains { $0.id == "og-image-below-recommended" } }
            let found = Set(model.issues.map(\.id))
            for expected in [
                "og-duplicate", "description-short", "viewport-missing", "og-type-missing", "og-url-missing",
                "jsonld-0-0-context-missing", "jsonld-0-0-article-required", "og-image-below-recommended", "favicon-missing",
            ] {
                XCTAssertTrue(found.contains(expected), "expected \(expected), got \(found.sorted())")
            }
            for absent in ["title-missing", "og-title-missing", "og-image-missing", "canonical-missing", "lang-missing", "charset-missing", "og-image-unreachable"] {
                XCTAssertFalse(found.contains(absent), "unexpected \(absent)")
            }
            XCTAssertTrue(model.suggestedHead.contains("<meta property=\"og:type\" content=\"website\">"), model.suggestedHead)
            XCTAssertGreaterThan(model.summary.warnings, 0)
            XCTAssertTrue((0...100).contains(model.summary.shareReadiness))

            _ = try await session.evaluate("""
                document.title = 'Changed title';
                var tag = document.createElement('meta');
                tag.setAttribute('property', 'og:type');
                tag.setAttribute('content', 'website');
                document.head.appendChild(tag);
                """)
            try await self.waitUntil("the watcher to post the change") { model.snapshot?.title == "Changed title" }
            XCTAssertEqual(model.snapshot?.content(of: "og:type"), "website")
            XCTAssertFalse(model.issues.contains { $0.id == "og-type-missing" }, "the finding must follow the page")

            session.select(panel: .elements)
            try await Task.sleep(for: .milliseconds(300))
            _ = try await session.evaluate("document.title = 'Changed while hidden'")
            try await Task.sleep(for: .milliseconds(1200))
            XCTAssertEqual(model.snapshot?.title, "Changed title", "a hidden panel must not read the page")
            session.select(panel: .metadata)
            try await self.waitUntil("the panel to catch up on return") { model.snapshot?.title == "Changed while hidden" }
        }
    }

    func testShareImagesAndVideosAreShownLargeAndIconsSmall() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: [
                "/og.png": .init(contentType: "image/png", data: self.pngData(width: 1200, height: 630), supportsRangeRequests: true),
                "/icon.png": .init(contentType: "image/png", data: self.pngData(width: 64, height: 64), supportsRangeRequests: true),
                "/clip.mp4": .init(contentType: "video/mp4", data: LivePlatformCodecFixtures.avcAacMP4, supportsRangeRequests: true),
                "/player": .init(contentType: "text/html; charset=utf-8", body: "<!DOCTYPE html><title>Player</title>"),
            ])
            let base = server.baseURL.absoluteString
            server.setRoute(.init(contentType: "text/html; charset=utf-8", body: """
                <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Media page</title>
                <meta property="og:title" content="Media page"><meta property="og:image" content="\(base)/og.png">
                <meta property="og:video" content="\(base)/clip.mp4"><meta name="twitter:player" content="\(base)/player">
                <link rel="icon" href="/icon.png"></head><body><h1>Media</h1></body></html>
                """), at: "/")
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer {
                server.stop()
                window.orderOut(nil)
                contents.close()
            }
            let session = OrbitDevToolsStore.shared.ensureSession(for: contents)
            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            OrbitDevToolsStore.shared.open(contents, panel: .metadata, inspectAt: nil, armPicker: false)
            session.select(panel: .metadata)
            let model = session.metadata

            try await self.waitUntil("the pictures and the first frame", timeout: .seconds(20)) {
                model.thumbnail(for: base + "/og.png") != nil && model.thumbnail(for: base + "/clip.mp4") != nil
                    && model.thumbnail(for: base + "/icon.png") != nil && model.images[base + "/player"] != nil
            }
            XCTAssertEqual(model.videos.map(\.url), [base + "/clip.mp4", base + "/player"])
            XCTAssertEqual(model.imageEntries.map(\.isShareImage), [true, false])
            XCTAssertNotNil(model.images[base + "/clip.mp4"]?.width, "a video's size comes from its track")
            XCTAssertNil(model.thumbnail(for: base + "/player"), "a player page is not a video file")

            let picture = try await self.render(OrbitMetadataImagesSection(model: model).frame(width: 420), named: "metadata-media")
            // the share image is flat blue: count how much of the panel's width it covers
            let row = (0..<picture.pixelsWide).filter { x in
                guard let color = picture.colorAt(x: x, y: picture.pixelsHigh / 8)?.usingColorSpace(.deviceRGB) else { return false }
                return color.blueComponent > 0.6 && color.redComponent < 0.4
            }
            XCTAssertGreaterThan(Double(row.count) / Double(picture.pixelsWide), 0.85, "the share image is still small")
        }
    }

    private func render(_ view: some View, named name: String) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.background(Color.white).environment(\.colorScheme, .light))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let attachment = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return rep
    }
}
