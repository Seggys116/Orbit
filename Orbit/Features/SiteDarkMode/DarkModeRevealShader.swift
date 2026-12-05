import SwiftUI

enum DarkModeRevealShader {
    static let library: ShaderLibrary? = {
        #if os(macOS)
        let name = "DarkModeReveal"
        #elseif targetEnvironment(simulator)
        let name = "DarkModeReveal-iphonesimulator"
        #else
        let name = "DarkModeReveal-iphoneos"
        #endif
        guard let url = Bundle.main.url(forResource: name, withExtension: "metallib") else { return nil }
        return ShaderLibrary(url: url)
    }()

    // the page's own wipe uses the same duration and curve (see SiteDarkModeScript.transitionSource).
    static let duration: Double = 0.7
    static let crossfadeDuration: Double = 0.25
}

/// the metallic rim that travels with the page's circular wipe. it draws nothing else, never takes a hit, and the host
/// removes it in onFinished. start it when the toggle is sent to the page; `origin` is in the overlay's own points.
struct DarkModeRevealOverlay: View {
    let origin: CGPoint
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: Double = 0
    @State private var started = false

    var body: some View {
        GeometryReader { proxy in
            content(size: proxy.size)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear(perform: start)
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if let library = DarkModeRevealShader.library, !reduceMotion {
            Color.clear.modifier(DarkModeRevealProgress(progress: progress) { value in
                Rectangle().fill(
                    library.darkModeRim(
                        .float2(size),
                        .float2(origin),
                        .float(value)
                    )
                )
            })
        } else {
            Color.clear
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        guard DarkModeRevealShader.library != nil, !reduceMotion else {
            // the page crossfades on its own; there is no rim to draw
            Task {
                try? await Task.sleep(for: .seconds(DarkModeRevealShader.crossfadeDuration))
                onFinished()
            }
            return
        }
        withAnimation(.timingCurve(0.2, 0.0, 0.0, 1.0, duration: DarkModeRevealShader.duration), completionCriteria: .logicallyComplete) {
            progress = 1
        } completion: {
            onFinished()
        }
    }
}

// drives the shader parameter per frame by interpolating progress through animatableData.
private struct DarkModeRevealProgress<Result: View>: ViewModifier, Animatable {
    var progress: Double
    let build: (Double) -> Result

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        build(progress)
    }
}
