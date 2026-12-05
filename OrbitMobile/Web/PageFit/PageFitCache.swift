import Foundation

nonisolated struct PageFitOutcome: Equatable, Sendable {
    let css: PageFitCSS
    let usedAppleIntelligence: Bool
}

nonisolated struct PageFitCacheKey: Hashable, Sendable {
    let host: String
    let pathBucket: String
    let widthBucket: Int
    let signature: Int
    let appleIntelligence: Bool

    init(url: URL, host: String, result: PageFitProbeResult, appleIntelligence: Bool) {
        self.host = host
        pathBucket = url.pathComponents.dropFirst().first ?? ""
        widthBucket = Int((Double(result.viewportWidth) / 10).rounded()) * 10
        self.appleIntelligence = appleIntelligence
        var hasher = Hasher()
        hasher.combine(result.overflowsHorizontally)
        for finding in result.findings {
            hasher.combine(finding.selector)
            hasher.combine(finding.problem)
            hasher.combine(finding.w / 10)
            hasher.combine(finding.h / 10)
        }
        signature = hasher.finalize()
    }
}

final class PageFitCache {
    private let capacity: Int
    private var entries: [PageFitCacheKey: PageFitOutcome] = [:]
    private var order: [PageFitCacheKey] = []

    init(capacity: Int = 200) {
        self.capacity = capacity
    }

    func outcome(for key: PageFitCacheKey) -> PageFitOutcome? {
        guard let value = entries[key] else { return nil }
        touch(key)
        return value
    }

    func store(_ outcome: PageFitOutcome, for key: PageFitCacheKey) {
        entries[key] = outcome
        touch(key)
        while order.count > capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }

    private func touch(_ key: PageFitCacheKey) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}
