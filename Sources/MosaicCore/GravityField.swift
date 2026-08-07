import CoreGraphics
import Foundation

/// The cursor's protected space in the wall.
///
/// The renderer keeps spring state for each layer. This value intentionally has
/// none: its target must be reproducible for drawing and hit testing to agree.
public struct GravityField: Sendable, Equatable {

    public struct Candidate: Sendable, Equatable {
        public let index: Int
        public let frame: CGRect

        public init(index: Int, frame: CGRect) {
            self.index = index
            self.frame = frame
        }
    }

    public let coreRadius: CGFloat
    public let radius: CGFloat

    public init(coreRadius: CGFloat, radius: CGFloat, maximumCellSize: CGSize) {
        precondition(coreRadius.isFinite && coreRadius >= 0, "coreRadius must be finite and non-negative")
        precondition(radius.isFinite && radius > 0, "radius must be finite and positive")
        precondition(maximumCellSize.width.isFinite && maximumCellSize.height.isFinite
                     && maximumCellSize.width >= 0 && maximumCellSize.height >= 0,
                     "maximumCellSize must be finite and non-negative")

        let maximumEffectiveRadius = hypot(maximumCellSize.width / 2, maximumCellSize.height / 2)
        precondition(radius >= 2 * (coreRadius + maximumEffectiveRadius),
                     "radius must be at least twice the protected radius plus the largest cell circumradius")

        self.coreRadius = coreRadius
        self.radius = radius
    }

    /// The centre a non-focal cell should spring toward for this cursor position.
    public func displacedCenter(cursor: CGPoint, cellFrame: CGRect, cellIndex: Int) -> CGPoint {
        let center = CGPoint(x: cellFrame.midX, y: cellFrame.midY)
        let delta = CGPoint(x: center.x - cursor.x, y: center.y - cursor.y)
        let distance = hypot(delta.x, delta.y)
        guard distance < radius else { return center }

        let effectiveRadius = hypot(cellFrame.width / 2, cellFrame.height / 2)
        let protectedRadius = coreRadius + effectiveRadius
        let progress = min(max(distance / radius, 0), 1)
        let targetDistance = distance + protectedRadius * pow(1 - progress, 2)
        let direction = distance > Self.directionEpsilon
            ? CGPoint(x: delta.x / distance, y: delta.y / distance)
            : Self.stableFallback(for: cellIndex)

        return CGPoint(
            x: cursor.x + direction.x * targetDistance,
            y: cursor.y + direction.y * targetDistance
        )
    }

    /// One scalar spring serves position components, focal scale, and radius.
    public static func spring(
        position: CGFloat,
        velocity: CGFloat,
        target: CGFloat,
        deltaTime: CGFloat,
        angularFrequency: CGFloat
    ) -> (position: CGFloat, velocity: CGFloat) {
        precondition(deltaTime >= 0, "deltaTime must be non-negative")
        precondition(angularFrequency > 0, "angularFrequency must be positive")

        let displacement = position - target
        let decay = exp(-angularFrequency * deltaTime)
        let velocityTerm = velocity + angularFrequency * displacement
        let nextDisplacement = (displacement + velocityTerm * deltaTime) * decay
        let nextVelocity = (velocity - angularFrequency * velocityTerm * deltaTime) * decay
        return (target + nextDisplacement, nextVelocity)
    }

    /// The closest centre inside the field, retaining the incumbent unless another
    /// candidate is meaningfully closer. The margin prevents edge flicker.
    public func focalCell(
        candidates: [Candidate],
        incumbent: Int?,
        cursor: CGPoint
    ) -> Int? {
        let distances = candidates.compactMap { candidate -> (index: Int, distance: CGFloat)? in
            let distance = hypot(candidate.frame.midX - cursor.x, candidate.frame.midY - cursor.y)
            guard distance <= radius else { return nil }
            return (candidate.index, distance)
        }
        guard let nearest = distances.min(by: { lhs, rhs in
            lhs.distance == rhs.distance ? lhs.index < rhs.index : lhs.distance < rhs.distance
        }) else {
            return nil
        }
        guard let incumbent,
              let current = distances.first(where: { $0.index == incumbent }),
              nearest.index != incumbent else {
            return nearest.index
        }
        return nearest.distance < current.distance * (1 - Self.hysteresis) ? nearest.index : incumbent
    }

    private static let directionEpsilon: CGFloat = 0.000_001
    private static let hysteresis: CGFloat = 0.15

    private static func stableFallback(for cellIndex: Int) -> CGPoint {
        var value = UInt64(truncatingIfNeeded: cellIndex) &+ 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31

        let angle = CGFloat(value) / CGFloat(UInt64.max) * 2 * .pi
        return CGPoint(x: cos(angle), y: sin(angle))
    }
}
