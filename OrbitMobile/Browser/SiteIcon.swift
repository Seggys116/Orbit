import Observation
import SwiftUI
import UIKit
import WebKit

// favicons come straight from the site, never a third-party icon service: the icons a loaded page declares (svg ones
// drawn into a bitmap inside the page), else apple-touch-icon and favicon.ico at the site's root. icons read from pages
// are kept on disk so they survive a relaunch.
@MainActor
final class SiteIconCache {
    static let shared = SiteIconCache()

    @Observable
    final class Entry {
        fileprivate(set) var image: UIImage?
    }

    private var entries: [String: Entry] = [:]
    private var missing: Set<String> = []
    private var inFlight: Set<String> = []
    private var harvested: Set<String> = []
    private var harvesting: Set<String> = []
    // the newest page to ask while its host was already being read.
    private var nextPages: [String: PageReference] = [:]

    private struct PageReference {
        weak var webView: WKWebView?
    }
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 8
        configuration.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 40 << 20)
        return URLSession(configuration: configuration)
    }()

    init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trim() }
        }
    }

    // icons come back from disk when next drawn. an entry still waiting for one is kept, as a view is watching it.
    private func trim() {
        entries = entries.filter { $0.value.image == nil }
        missing.removeAll()
        harvested.removeAll()
    }

    func image(for host: String?) -> UIImage? {
        guard let host = host?.lowercased() else { return nil }
        let entry = entry(host)
        if entry.image == nil { load(host) }
        return entry.image
    }

    private func entry(_ host: String) -> Entry {
        if let entry = entries[host] { return entry }
        let entry = Entry()
        entries[host] = entry
        return entry
    }

    private func load(_ host: String) {
        guard !missing.contains(host), !inFlight.contains(host) else { return }
        inFlight.insert(host)
        let candidates = ["apple-touch-icon.png", "apple-touch-icon-precomposed.png", "favicon.ico"]
            .compactMap { URL(string: "https://\(host)/\($0)") }
        let file = Self.file(for: host)
        Task {
            var found = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return Self.decoded(data)
            }.value
            for url in candidates where found == nil {
                guard let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = await Self.decode(data), image.size.width >= 16 else { continue }
                found = image
                break
            }
            inFlight.remove(host)
            let entry = entry(host)
            guard entry.image == nil else { return }
            if let found { entry.image = found } else { missing.insert(host) }
        }
    }

    // reads the icons a loaded page declares, including ones its scripts add after load and svg icons, which the
    // root-path guesses never find. a page that adds its icon late gets a second look.
    func harvest(from webView: WKWebView, pageURL: URL) {
        guard let scheme = pageURL.scheme, ["http", "https"].contains(scheme), let host = pageURL.host()?.lowercased() else { return }
        guard !harvested.contains(host) else { return }
        nextPages[host] = PageReference(webView: webView)
        guard harvesting.insert(host).inserted else { return }
        Task { @MainActor in
            // one read of a host at a time; a page that asked meanwhile gets its turn if this one found nothing.
            while !harvested.contains(host), let next = nextPages.removeValue(forKey: host) {
                await readIcon(of: next, host: host)
            }
            nextPages[host] = nil
            harvesting.remove(host)
        }
    }

    // a script may add its icon well after load, so the page is read a few times before giving up.
    private func readIcon(of page: PageReference, host: String) async {
        for delay in [0.0, 1.5, 4.0, 8.0] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let webView = page.webView, webView.url?.host()?.lowercased() == host else { return }
            if let image = await pageIcon(in: webView) {
                harvested.insert(host)
                entry(host).image = image
                missing.remove(host)
                Self.save(image, for: host)
                return
            }
        }
    }

    private func pageIcon(in webView: WKWebView) async -> UIImage? {
        let result = try? await webView.callAsyncJavaScript(Self.harvestScript, in: nil, contentWorld: .world(name: "OrbitChrome"))
        guard let info = result as? [String: Any] else { return nil }
        if let png = info["png"] as? String, let image = Self.decodePNG(png) {
            return image
        }
        // an svg on another origin cannot be read back from a canvas; fetched directly, it draws untainted as a
        // data url.
        if let href = info["svg"] as? String, let url = URL(string: href),
           let (data, response) = try? await session.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200 {
            let source = "data:image/svg+xml;base64," + data.base64EncodedString()
            let drawn = try? await webView.callAsyncJavaScript(Self.rasterScript, arguments: ["source": source], in: nil, contentWorld: .world(name: "OrbitChrome"))
            if let png = drawn as? String, let image = Self.decodePNG(png) { return image }
        }
        // a raster icon on another origin cannot be read back from a canvas; fetch it directly instead.
        if let href = info["href"] as? String, let url = URL(string: href),
           let (data, response) = try? await session.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let image = await Self.decode(data), image.size.width >= 16 {
            return image
        }
        return nil
    }

    // best declared icon first: apple-touch, then svg, then the largest bitmap. mask icons are single-colour
    // silhouettes and are left out.
    private static let harvestScript = """
    const links = [...document.querySelectorAll('link[rel]')].filter(l => {
        const rel = l.rel.toLowerCase();
        return l.href && rel.includes('icon') && !rel.includes('mask-icon');
    });
    if (!links.length) { return null; }
    const isSVG = l => (l.type || '').includes('svg') || /\\.svg(\\?|#|$)/i.test(l.href) || l.href.startsWith('data:image/svg');
    const score = l => {
        if (l.rel.toLowerCase().includes('apple-touch')) { return 400; }
        if (isSVG(l)) { return 300; }
        const match = ((l.sizes && l.sizes.value) || '').match(/(\\d+)x/);
        return match ? Math.min(Number(match[1]), 256) : 100;
    };
    links.sort((a, b) => score(b) - score(a));
    for (const link of links) {
        const image = new Image();
        try {
            await new Promise((resolve, reject) => { image.onload = resolve; image.onerror = reject; image.src = link.href; });
        } catch (error) {
            if (isSVG(link) && !link.href.startsWith('data:')) { return { svg: link.href }; }
            continue;
        }
        const canvas = document.createElement('canvas');
        canvas.width = 128;
        canvas.height = 128;
        const context = canvas.getContext('2d');
        context.drawImage(image, 0, 0, 128, 128);
        try {
            const pixels = context.getImageData(0, 0, 128, 128).data;
            let drawn = false;
            for (let i = 3; i < pixels.length; i += 4) { if (pixels[i] > 8) { drawn = true; break; } }
            if (!drawn) { continue; }
            return { png: canvas.toDataURL('image/png') };
        } catch (error) {
            return isSVG(link) ? { svg: link.href } : { href: link.href };
        }
    }
    return null;
    """

    // draws one svg (as a data url) into a 128 px bitmap; null when it draws nothing.
    private static let rasterScript = """
    const image = new Image();
    await new Promise((resolve, reject) => { image.onload = resolve; image.onerror = reject; image.src = source; });
    const canvas = document.createElement('canvas');
    canvas.width = 128;
    canvas.height = 128;
    const context = canvas.getContext('2d');
    context.drawImage(image, 0, 0, 128, 128);
    const pixels = context.getImageData(0, 0, 128, 128).data;
    for (let i = 3; i < pixels.length; i += 4) { if (pixels[i] > 8) { return canvas.toDataURL('image/png'); } }
    return null;
    """

    private static func decodePNG(_ dataURL: String) -> UIImage? {
        guard let comma = dataURL.firstIndex(of: ","), let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else { return nil }
        return UIImage(data: data)
    }

    @concurrent nonisolated private static func decode(_ data: Data) async -> UIImage? {
        decoded(data)
    }

    nonisolated private static func decoded(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private static var folder: URL { URL.cachesDirectory.appendingPathComponent("SiteIcons") }

    private static func file(for host: String) -> URL {
        folder.appendingPathComponent(host.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-"))) ?? host)
            .appendingPathExtension("png")
    }

    private static func save(_ image: UIImage, for host: String) {
        let url = file(for: host)
        Task.detached(priority: .utility) {
            guard let data = image.pngData() else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

struct SiteIcon: View {
    var url: URL?
    var size: CGFloat = 20
    var cornerRadius: CGFloat? = nil

    private var host: String? {
        guard let url, let scheme = url.scheme, ["http", "https"].contains(scheme) else { return nil }
        return url.host()
    }

    var body: some View {
        let radius = cornerRadius ?? size * 0.24
        Group {
            if let image = SiteIconCache.shared.image(for: host) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Monogram(host: host, size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct Monogram: View {
    var host: String?
    var size: CGFloat

    private var letter: String {
        let trimmed = (host ?? "").replacingOccurrences(of: "www.", with: "")
        return trimmed.first.map { String($0).uppercased() } ?? "•"
    }

    private var hue: Double {
        let sum = (host ?? "").unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Double(sum % 360) / 360
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hue: hue, saturation: 0.45, brightness: 0.78), Color(hue: hue, saturation: 0.55, brightness: 0.58)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(letter)
                .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}
