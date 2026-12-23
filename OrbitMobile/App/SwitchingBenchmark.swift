import QuartzCore
import SwiftUI
import UIKit

// `-OrbitDemo YES -OrbitJourney measure-switching -OrbitPage URL` times each switch to a painted page into switching.json.
@MainActor
enum SwitchingBenchmark {
    private final class Frames: NSObject {
        var onFrame: () -> Void = {}
        @objc func tick() { onFrame() }
    }

    static func run(on browser: MobileBrowser) async {
        guard let base = browser.launch.pageURL, browser.spaces.count >= 2 else { return }
        let spaces = Array(browser.spaces.filter { !$0.isTemporary }.prefix(2))
        var tabs: [[TabID]] = [[], []]
        for (index, space) in spaces.enumerated() {
            for page in 0..<6 {
                tabs[index].append(browser.store.openTab(url: base.appending(path: "p\(index)\(page)"), in: space.id, activate: page == 0))
            }
        }
        browser.switchSpace(spaces[0].id)
        browser.select(tabs[0][0])
        _ = await painted(tabs[0][0], in: browser)
        try? await Task.sleep(for: .seconds(6))

        var results: [String: [Double]] = [:]
        func measure(_ name: String, _ tabID: TabID, rest: Duration = .milliseconds(700), _ change: () -> Void) async {
            let start = CACurrentMediaTime()
            change()
            results[name + "Call", default: []].append((CACurrentMediaTime() - start) * 1000)
            results[name, default: []].append((await painted(tabID, in: browser) - start) * 1000)
            try? await Task.sleep(for: rest)
        }
        await measure("firstSpaceSwitch", tabs[1][0]) { browser.switchSpace(spaces[1].id) }
        for _ in 0..<4 {
            await measure("spaceSwitch", tabs[0][0]) { browser.switchSpace(spaces[0].id) }
            await measure("spaceSwitch", tabs[1][0]) { browser.switchSpace(spaces[1].id) }
        }
        // someone reads the page for a while before switching, so nothing of the last switch is still going on.
        for _ in 0..<2 {
            await measure("restedSpaceSwitch", tabs[0][0], rest: .milliseconds(2500)) { browser.switchSpace(spaces[0].id) }
            await measure("restedSpaceSwitch", tabs[1][0], rest: .milliseconds(2500)) { browser.switchSpace(spaces[1].id) }
        }
        browser.switchSpace(spaces[0].id)
        try? await Task.sleep(for: .seconds(1))
        for page in 1..<6 { await measure("firstTabSwitch", tabs[0][page]) { browser.select(tabs[0][page]) } }
        for page in [4, 5, 4, 5, 3, 5, 0, 1, 2, 0] { await measure("tabSwitch", tabs[0][page]) { browser.select(tabs[0][page]) } }
        // twelve pages were opened, so the first space's are the ones a small limit has dropped by now.
        for page in 1..<6 {
            browser.switchSpace(spaces[1].id)
            browser.select(tabs[1][page])
            _ = await painted(tabs[1][page], in: browser)
        }
        browser.switchSpace(spaces[0].id)
        for page in 0..<6 { await measure("returnAfterManyTabs", tabs[0][page]) { browser.select(tabs[0][page]) } }

        let live = browser.pages.liveTabs.count
        let body = results.map { name, values in
            "\"\(name)\":[\(values.map { String(format: "%.0f", $0) }.joined(separator: ","))]"
        }.sorted().joined(separator: ",")
        try? Data("{\(body),\"livePages\":\(live)}\n".utf8).write(to: URL.documentsDirectory.appending(path: "switching.json"))
        exit(0)
    }

    // the time the tab's own web view is on screen with its content drawn, not a snapshot standing in for it.
    private static func painted(_ tabID: TabID, in browser: MobileBrowser) async -> CFTimeInterval {
        let frames = Frames()
        let link = CADisplayLink(target: frames, selector: #selector(Frames.tick))
        let deadline = CACurrentMediaTime() + 15
        let time: CFTimeInterval = await withCheckedContinuation { continuation in
            var finished = false
            frames.onFrame = {
                guard !finished else { return }
                let now = CACurrentMediaTime()
                let live = browser.pages.existing(tabID)
                let isShown = browser.activeTab?.id == tabID && live?.webView.superview is WebContainerView
                    && live?.webView.window != nil && live?.state.hasDrawnFirstFrame == true && live?.state.needsRepaint == false
                guard isShown || now > deadline else { return }
                finished = true
                continuation.resume(returning: now)
            }
            link.add(to: .main, forMode: .common)
        }
        link.invalidate()
        return time
    }
}
