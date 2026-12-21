import SwiftUI

// demo builds only: draws what the system keeps for itself, so a screenshot taken without the hardware shows the camera
// and status area the page flows around, and the fold between the panes.
struct DemoCutoutOverlay: View {
    @Environment(\.screenGeometry) private var screen
    @Environment(\.duoPosture) private var posture

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                // the system reports the camera and the larger region round it: the camera is drawn solid, the region faintly.
                let camera = screen.occlusions.min { $0.width * $0.height < $1.width * $1.height }
                ForEach(Array(screen.occlusions.enumerated()), id: \.offset) { _, rect in
                    if rect == camera {
                        Circle().fill(.black).frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                    } else {
                        RoundedRectangle(cornerRadius: 24)
                            .strokeBorder(.white.opacity(0.35), lineWidth: 1)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
                if let division = posture.division {
                    Rectangle()
                        .fill(.black.opacity(0.55))
                        .frame(width: division.width, height: division.height)
                        .offset(x: division.minX, y: division.minY)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
