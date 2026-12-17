// runs the layout category against a real page. one page is flawed once per audit; the other is clean.

import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Orbit

@MainActor
// excluded on github-hosted runners: hosts a real window, which needs the app open.
final class OrbitInspectLighthouseLayoutLiveTests: XCTestCase {
    private static let layoutAuditIDs: Set<String> = [
        "layout-text-padding", "layout-edge-gutters", "layout-spacing-scale", "layout-sibling-rhythm", "layout-alignment",
        "layout-clipped-text", "layout-overlap", "layout-line-length", "layout-line-height", "layout-type-scale",
        "layout-target-spacing", "layout-image-distortion", "layout-fixed-coverage", "layout-heading-proximity",
    ]

    // a 1 x 1 gif, so the page needs no second request and the image has a real natural shape of 1:1.
    private static let pixel = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"

    private static let spacers = stride(from: 3, through: 33, by: 2)
        .map { "<div style=\"padding:\($0)px\">Spacer \($0)</div>" }.joined()

    private static let sizes = [11, 13, 14, 15, 17, 18, 20, 24, 28, 36]
        .map { "<div style=\"font-size:\($0)px\">Sample text set at \($0) pixels for the scale</div>" }.joined()

    private static let longLine = String(repeating: "A readable sentence that keeps going without a break for a long time. ", count: 12)
    private static let tightLines = String(repeating: "Lines pressed tightly together with no space. ", count: 5)

    private static let flawedHTML = """
    <!DOCTYPE html>
    <html lang="en"><head><meta charset="utf-8"><title>Flawed layout fixture</title>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="description" content="A page with one deliberate layout flaw for every layout audit">
    <style>
      html, body { margin: 0; padding: 0; }
      body { font: 16px/1.5 Helvetica, Arial, sans-serif; color: #111; background: #fff; }
      main { padding: 0 24px 420px; }
      p.edge { margin: 16px 0; padding: 0 0 0 4px; }
      .cramped { display: inline-block; background: #e8eefc; border: 1px solid #8899bb; padding: 0 1px; margin: 16px 0; }
      .gappy { margin: 0; padding: 0; list-style: none; }
      .gappy li:nth-child(1), .gappy li:nth-child(2) { margin-bottom: 8px; }
      .gappy li:nth-child(3) { margin-bottom: 18px; }
      .stack .blk { height: 24px; width: 200px; }
      .stack .off { margin-left: 2px; }
      .clip { width: 120px; height: 30px; overflow: hidden; white-space: nowrap; margin: 16px 0; }
      .over { position: relative; height: 40px; }
      .over span { position: absolute; left: 0; top: 0; white-space: nowrap; }
      p.wide { width: 1000px; margin: 0 0 16px; }
      p.tight { width: 300px; line-height: 1; margin: 0 0 16px; }
      .btns { margin: 16px 0; }
      .btns button { width: 20px; height: 20px; padding: 0; margin: 0 2px 0 0; border: 1px solid #888; font: inherit; font-size: 11px; }
      .stretched { display: block; width: 400px; height: 100px; margin: 16px 0; }
      .sec p { margin: 0; }
      .sec h2 { margin: 0 0 40px; font-size: 22px; }
      .bar { position: fixed; left: 0; right: 0; bottom: 0; height: 400px; background: #223; color: #fff; padding: 16px 24px; box-sizing: border-box; }
    </style></head>
    <body>
    <p class="edge">Text hugging the left edge of the screen</p>
    <main>
      <h1>Flawed layout fixture</h1>
      <div class="cramped">Cramped card</div>
      <div class="spacers">\(spacers)</div>
      <ul class="gappy"><li class="row">Item one</li><li class="row">Item two</li><li class="row">Item three</li><li class="row">Item four</li></ul>
      <div class="stack"><div class="blk">Block A</div><div class="blk">Block B</div><div class="blk">Block C</div><div class="blk off">Block D</div></div>
      <div class="clip">This sentence is far too long to fit inside its small fixed width box</div>
      <div class="over"><span>Overlapping headline text</span><span>second line colliding</span></div>
      <p class="wide">\(longLine)</p>
      <p class="tight">\(tightLines)</p>
      <div class="sizes">\(sizes)</div>
      <div class="btns"><button>A</button><button>B</button></div>
      <img class="stretched" alt="" width="400" height="100" src="\(pixel)">
      <section class="sec"><p>Paragraph before the heading.</p><h2>Heading hugging the previous block</h2><p>Paragraph the heading introduces.</p></section>
    </main>
    <div class="bar">Fixed bar that covers a good part of the screen</div>
    </body></html>
    """

    private static let cleanHTML = """
    <!DOCTYPE html>
    <html lang="en"><head><meta charset="utf-8"><title>Clean layout fixture</title>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="description" content="A page that is laid out carefully">
    <style>
      html, body { margin: 0; padding: 0; }
      body { font: 16px/1.6 Helvetica, Arial, sans-serif; color: #222; background: #fff; }
      button { font: inherit; }
      header { position: fixed; top: 0; left: 0; right: 0; height: 56px; line-height: 56px; padding: 0 24px; border-bottom: 1px solid #ddd; background: #fff; }
      .page { max-width: 640px; margin: 0 auto; padding: 88px 24px 32px; }
      h1 { font-size: 32px; line-height: 1.2; margin: 0 0 16px; }
      h2 { font-size: 24px; line-height: 1.3; margin: 32px 0 8px; }
      p { margin: 0 0 16px; }
      .list { margin: 0 0 16px; padding: 0; list-style: none; }
      .list li { margin: 0 0 8px; }
      .cards { display: flex; gap: 16px; margin: 0 0 16px; }
      .card { flex: 1; padding: 16px; background: #f4f6fa; border: 1px solid #d5dbe6; }
      .stack div { height: 24px; width: 200px; }
      .actions { margin: 16px 0 0; }
      .actions button { height: 48px; padding: 0 24px; margin: 0 16px 0 0; }
      .figure { display: block; width: 96px; height: 96px; margin: 0 0 16px; }
    </style></head>
    <body>
    <header>Clean layout fixture</header>
    <main class="page">
      <h1>A carefully laid out page</h1>
      <p>This paragraph is set in a comfortable column. It is long enough to wrap onto several lines, with a generous line height, so that its length and its spacing can both be judged. Nothing here is cramped, cut off or stretched, and everything lines up.</p>
      <p>A second paragraph sits the same distance below the first, as every repeated item on this page does, and it also wraps over a few lines so that the measurement has more than one block of text to look at.</p>
      <h2>A heading that belongs to its text</h2>
      <p>The heading above has more space over it than under it, which groups it with this paragraph. <a href="/elsewhere">A link inside the sentence</a> carries on in the same line of text.</p>
      <ul class="list"><li>First entry</li><li>Second entry</li><li>Third entry</li><li>Fourth entry</li></ul>
      <div class="cards"><div class="card">Card one</div><div class="card">Card two</div><div class="card">Card three</div></div>
      <div class="stack"><div>Row A</div><div>Row B</div><div>Row C</div><div>Row D</div></div>
      <img class="figure" alt="A square picture" width="96" height="96" src="\(pixel)">
      <div class="actions"><button>Save changes</button><button>Cancel</button></div>
    </main>
    </body></html>
    """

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

    private func runLighthouse(
        html: String, device: LHDevice, _ check: @escaping (LHReport) async throws -> Void
    ) throws {
        try WebKitLiveEngineHost.runLive(timeout: 150) {
            let server = try LiveHTTPTestServer(routes: ["/": .init(contentType: "text/html; charset=utf-8", body: html)])
            let contents = try await WebKitLiveEngineHost.makeContents()
            let size = NSSize(width: 1000, height: 900)
            let host = NSHostingView(rootView: WebContentsHostView(contents: contents).frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            contents.setVisible(true)
            let session = OrbitDevToolsStore.shared.ensureSession(for: contents)
            let lighthouse = session.lighthouse
            let savedDevice = lighthouse.device
            defer {
                lighthouse.device = savedDevice
                OrbitDevToolsStore.shared.close(contents)
                server.stop()
                window.orderOut(nil)
                contents.close()
            }
            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            try await self.waitUntil("agent hello") { session.pageURL.hasPrefix("http") }
            OrbitDevToolsStore.shared.open(contents, panel: .lighthouse, inspectAt: nil, armPicker: false)
            session.dock = .bottom
            session.select(panel: .lighthouse)
            if session.device.isActive { session.toggleDeviceToolbar() }

            lighthouse.device = device
            lighthouse.runMode = .navigation
            lighthouse.runCount = 1
            lighthouse.startRun()
            try await self.waitUntil("the report", timeout: .seconds(90)) {
                if case .failed(let reason) = lighthouse.runState {
                    XCTFail("the run failed: \(reason)")
                    throw CancellationError()
                }
                return lighthouse.currentReport != nil
            }
            try await check(try XCTUnwrap(lighthouse.currentReport))
        }
    }

    private func layoutAudits(_ report: LHReport) -> [LHAuditResult] {
        report.audits.filter { $0.category == .layout }
    }

    private func flaggedIDs(_ report: LHReport) -> Set<String> {
        Set(layoutAudits(report).filter { $0.band == .failed || $0.band == .warning }.map(\.id))
    }

    private func describe(_ report: LHReport) -> String {
        layoutAudits(report).map { "\($0.id)=\($0.status.rawValue) \($0.displayValue)" }.joined(separator: "; ")
    }

    func testFlawedPageTripsEveryLayoutAudit() throws {
        try runLighthouse(html: Self.flawedHTML, device: .desktop) { report in
            let emulation = try XCTUnwrap(report.emulation)
            XCTAssertTrue(emulation.viewportApplied, "measured \(emulation.measuredWidth) x \(emulation.measuredHeight)")
            XCTAssertEqual(Set(self.layoutAudits(report).map(\.id)), Self.layoutAuditIDs, "the category lists every audit")

            let flagged = self.flaggedIDs(report)
            XCTAssertEqual(Self.layoutAuditIDs.subtracting(flagged), [], "not flagged: \(self.describe(report))")

            for audit in self.layoutAudits(report) where flagged.contains(audit.id) {
                XCTAssertNotNil(audit.howToFix, "\(audit.id) explains how to fix it")
                XCTAssertTrue(audit.items.contains { ($0.nodeID ?? 0) > 0 && !($0.selector ?? "").isEmpty && $0.label?.isEmpty == false },
                              "\(audit.id) names an element that can be revealed: \(audit.items)")
            }

            let score = try XCTUnwrap(report.scores.layout)
            XCTAssertLessThan(score, 90, "a page this flawed does not score as good")
            XCTAssertEqual(report.audits.first { $0.id == "layout-clipped-text" }?.items.first?.snippet?.contains("class=\"clip\""), true)
            XCTAssertEqual(report.audits.first { $0.id == "layout-image-distortion" }?.status, .fail)
        }
    }

    func testCleanPageHasNoLayoutFailureOrWarning() throws {
        try runLighthouse(html: Self.cleanHTML, device: .desktop) { report in
            let emulation = try XCTUnwrap(report.emulation)
            XCTAssertTrue(emulation.viewportApplied, "measured \(emulation.measuredWidth) x \(emulation.measuredHeight)")
            XCTAssertEqual(Set(self.layoutAudits(report).map(\.id)), Self.layoutAuditIDs)
            XCTAssertEqual(self.flaggedIDs(report), [], self.describe(report))
            let score = try XCTUnwrap(report.scores.layout, "the clean page measured nothing: \(self.describe(report))")
            XCTAssertGreaterThanOrEqual(score, 90)
        }
    }

    func testMobileRunMeasuresAtThePhoneWidthAndHoldsTargetsToTheTouchSize() throws {
        try runLighthouse(html: Self.flawedHTML, device: .mobile) { report in
            let emulation = try XCTUnwrap(report.emulation)
            XCTAssertEqual(emulation.measuredWidth, 412)
            let flagged = self.flaggedIDs(report)
            XCTAssertTrue(flagged.contains("layout-edge-gutters"), "text 4 px from the edge: \(self.describe(report))")
            XCTAssertTrue(flagged.contains("layout-target-spacing"), "two 20 px buttons 2 px apart: \(self.describe(report))")
            let targets = try XCTUnwrap(report.audits.first { $0.id == "layout-target-spacing" })
            XCTAssertTrue(targets.description.contains("48 px"), "a touch run states the touch size: \(targets.description)")
        }
    }
}
