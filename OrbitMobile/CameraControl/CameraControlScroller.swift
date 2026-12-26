import UIKit
import WebKit

// eases a page toward where the slider points, one frame at a time, so the slider's steps read as one movement.
@MainActor
final class CameraControlScroller: NSObject {
    struct Page {
        var scrollView: UIScrollView
        // told while the slider is moving the page, so the bars fold and unfold as they do under a finger.
        var setDriven: @MainActor (Bool) -> Void

        var travel: CameraControlTravel { CameraControlTravel(scrollView) }
        var percent: Double { travel.percent(at: scrollView.contentOffset.y) }
    }

    private var page: Page?
    private var target: CGFloat = 0
    private var link: CADisplayLink?

    func scroll(_ page: Page, toPercent percent: Double) {
        if self.page?.scrollView !== page.scrollView { stop() }
        self.page = page
        target = page.travel.offset(atPercent: percent)
        page.setDriven(true)
        if MobileMotion.reduceMotion {
            page.scrollView.contentOffset.y = target
            stop()
            return
        }
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(advance(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        page?.setDriven(false)
        page = nil
    }

    @objc private func advance(_ link: CADisplayLink) {
        // a finger on the page wins.
        guard let page, page.scrollView.window != nil, !page.scrollView.isTracking else {
            stop()
            return
        }
        let travel = page.travel
        let goal = min(max(target, travel.top), travel.bottom)
        let next = CameraControlTravel.step(from: page.scrollView.contentOffset.y, to: goal, elapsed: link.targetTimestamp - link.timestamp)
        page.scrollView.contentOffset.y = next
        if next == goal { stop() }
    }

    // the reader when it covers the page, else the page, else the list or article a site scrolls inside a fixed page.
    static func page(in browser: MobileBrowser) -> Page? {
        guard let live = browser.webTabForActive() else { return nil }
        if live.reader.isPresented {
            guard let view = live.reader.webView else { return nil }
            return Page(scrollView: view.scrollView) { [weak live] in live?.reader.isScrolledByControl = $0 }
        }
        let root = live.webView.scrollView
        let isTall = root.contentSize.height > root.bounds.height + 1
        if !isTall, let inner = largestScroller(in: root, coveringHalfOf: live.webView) {
            return Page(scrollView: inner) { _ in }
        }
        guard CameraControlTravel(root).isScrollable else { return nil }
        return Page(scrollView: root) { [weak live] in live?.isScrolledByControl = $0 }
    }

    private static func largestScroller(in root: UIView, coveringHalfOf webView: UIView) -> UIScrollView? {
        var best: (view: UIScrollView, area: CGFloat)?
        var waiting = root.subviews
        while let view = waiting.popLast() {
            waiting.append(contentsOf: view.subviews)
            guard let scrollView = view as? UIScrollView, scrollView.isScrollEnabled, !scrollView.isHidden,
                  scrollView.contentSize.height > scrollView.bounds.height + 1 else { continue }
            let visible = scrollView.convert(scrollView.bounds, to: webView).intersection(webView.bounds)
            guard !visible.isNull, visible.height >= webView.bounds.height / 2 else { continue }
            let area = visible.width * visible.height
            if area > best?.area ?? 0 { best = (scrollView, area) }
        }
        return best?.view
    }
}

private extension CameraControlTravel {
    init(_ scrollView: UIScrollView) {
        self.init(
            contentHeight: scrollView.contentSize.height,
            viewHeight: scrollView.bounds.height,
            topInset: scrollView.adjustedContentInset.top,
            bottomInset: scrollView.adjustedContentInset.bottom
        )
    }
}
