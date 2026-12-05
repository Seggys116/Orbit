import Foundation

/// Where the controller sends the blocker: the engine's sessions on the Mac, the web views' user content controllers on iOS.
@MainActor
public protocol ContentBlockerBinding: AnyObject {
    var supportsContentBlocking: Bool { get }
    var canCountBlockedRequests: Bool { get }
    func applyContentBlocker(_ blocker: ContentBlocker?) async
}
