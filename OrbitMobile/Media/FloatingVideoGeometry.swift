import CoreGraphics
import Foundation

nonisolated struct FloatingVideoGeometry {
    struct Corner: Equatable {
        var right: Bool
        var bottom: Bool
    }

    var area: CGRect
    var exclusions: [CGRect]

    func corner(center: CGPoint, velocity: CGPoint) -> Corner {
        Corner(right: center.x + velocity.x * 0.18 >= area.midX,
               bottom: center.y + velocity.y * 0.18 >= area.midY)
    }

    func size(width: CGFloat, aspect: CGFloat) -> CGSize {
        let ratio = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9
        let limit = min(area.width, area.height * ratio, 620)
        let width = min(limit, max(198, min(236, 132 * ratio), width))
        return CGSize(width: max(width, min(176, area.width)), height: max(width / ratio, min(132, area.height)))
    }

    func frame(size: CGSize, at corner: Corner) -> CGRect {
        let edge = CGRect(x: corner.right ? area.maxX - size.width : area.minX,
                          y: corner.bottom ? area.maxY - size.height : area.minY,
                          width: size.width, height: size.height)
        let obstacles = exclusions.map { $0.insetBy(dx: -8, dy: -8) }
        guard obstacles.contains(where: edge.intersects) else { return edge }
        let xs = [edge.minX, area.minX, area.maxX - size.width] + obstacles.flatMap { [$0.minX - size.width, $0.maxX] }
        let ys = [edge.minY, area.minY, area.maxY - size.height] + obstacles.flatMap { [$0.minY - size.height, $0.maxY] }
        var best = edge
        var distance = CGFloat.infinity
        for x in xs {
            for y in ys {
                let candidate = CGRect(origin: CGPoint(x: x, y: y), size: size)
                guard area.contains(candidate), !obstacles.contains(where: candidate.intersects) else { continue }
                let travel = hypot(x - edge.minX, y - edge.minY)
                if travel < distance {
                    best = candidate
                    distance = travel
                }
            }
        }
        return best
    }

    static func transform(from video: CGRect, to player: CGRect) -> CGAffineTransform {
        guard !video.isEmpty, !player.isEmpty else { return .identity }
        let scale = min(player.width / video.width, player.height / video.height)
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: player.midX - video.midX * scale, ty: player.midY - video.midY * scale)
    }
}
