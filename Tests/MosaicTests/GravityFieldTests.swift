import CoreGraphics
import Testing
@testable import MosaicCore

private func makeField(coreRadius: CGFloat, maximumCellSize: CGSize) -> GravityField {
    let maximumEffectiveRadius = hypot(maximumCellSize.width / 2, maximumCellSize.height / 2)
    return GravityField(
        coreRadius: coreRadius,
        radius: 2 * (coreRadius + maximumEffectiveRadius),
        maximumCellSize: maximumCellSize
    )
}

private func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
    hypot(first.x - second.x, first.y - second.y)
}

private func rectangleDistance(to point: CGPoint, frame: CGRect) -> CGFloat {
    let x = min(max(point.x, frame.minX), frame.maxX)
    let y = min(max(point.y, frame.minY), frame.maxY)
    return distance(point, CGPoint(x: x, y: y))
}

@Suite("Gravity field")
struct GravityFieldTests {

    /// Circumradius clearance is conservative, but it turns rectangle/disc
    /// separation into a property we can sweep without special-case geometry.
    @Test("Non-focal rectangles never enter the protected disc across a swept grid")
    func protectedDiscInvariant() {
        let sizes = [CGSize(width: 24, height: 24), CGSize(width: 80, height: 140), CGSize(width: 240, height: 90)]
        let coreRadius: CGFloat = 36
        let field = makeField(coreRadius: coreRadius, maximumCellSize: sizes[2])
        let cursorCoordinates = stride(from: -120 as CGFloat, through: 360, by: 60)

        for cursorX in cursorCoordinates {
            for cursorY in stride(from: -80 as CGFloat, through: 280, by: 60) {
                let cursor = CGPoint(x: cursorX, y: cursorY)
                for (sizeIndex, size) in sizes.enumerated() {
                    for horizontalDistance in stride(from: -field.radius, through: field.radius, by: 20) {
                        for verticalDistance in stride(from: -field.radius, through: field.radius, by: 20) {
                            let frame = CGRect(
                                x: cursor.x + horizontalDistance - size.width / 2,
                                y: cursor.y + verticalDistance - size.height / 2,
                                width: size.width,
                                height: size.height
                            )
                            let target = field.displacedCenter(
                                cursor: cursor,
                                cellFrame: frame,
                                cellIndex: sizeIndex
                            )
                            let displacedFrame = CGRect(
                                x: target.x - size.width / 2,
                                y: target.y - size.height / 2,
                                width: size.width,
                                height: size.height
                            )
                            #expect(rectangleDistance(to: cursor, frame: displacedFrame) >= coreRadius - 0.000_001)
                        }
                    }
                }
            }
        }
    }

    @Test("Displacement stays monotonic at every valid radius")
    func displacementIsMonotonic() {
        let sizes = [CGSize(width: 40, height: 40), CGSize(width: 180, height: 120)]
        for size in sizes {
            let minimumRadius = 2 * (30 + hypot(size.width / 2, size.height / 2))
            for radius in [minimumRadius, minimumRadius * 1.5, minimumRadius * 3] {
                let field = GravityField(coreRadius: 30, radius: radius, maximumCellSize: size)
                var previousDistance: CGFloat = -.infinity
                for initialDistance in stride(from: 0 as CGFloat, through: field.radius, by: 1) {
                    let frame = CGRect(x: initialDistance - size.width / 2, y: -size.height / 2,
                                       width: size.width, height: size.height)
                    let target = field.displacedCenter(cursor: .zero, cellFrame: frame, cellIndex: 1)
                    let targetDistance = distance(.zero, target)
                    #expect(targetDistance >= previousDistance - 0.000_001)
                    previousDistance = targetDistance
                }
            }
        }
    }

    @Test("A centred cell has one finite, stable fallback direction")
    func centredCellIsFiniteAndDeterministic() {
        let field = makeField(coreRadius: 30, maximumCellSize: CGSize(width: 80, height: 120))
        let frame = CGRect(x: -40, y: -60, width: 80, height: 120)
        let first = field.displacedCenter(cursor: .zero, cellFrame: frame, cellIndex: 42)
        let second = field.displacedCenter(cursor: .zero, cellFrame: frame, cellIndex: 42)

        #expect(first == second)
        #expect(first.x.isFinite && first.y.isFinite)
        #expect(distance(.zero, first) > 0)
    }

    @Test("Cells at and beyond the field radius do not move")
    func compactSupport() {
        let field = makeField(coreRadius: 30, maximumCellSize: CGSize(width: 100, height: 80))
        let size = CGSize(width: 100, height: 80)
        for initialDistance in [field.radius, field.radius + 1, field.radius * 3] {
            let frame = CGRect(x: initialDistance - size.width / 2, y: -size.height / 2,
                               width: size.width, height: size.height)
            #expect(field.displacedCenter(cursor: .zero, cellFrame: frame, cellIndex: 0)
                    == CGPoint(x: frame.midX, y: frame.midY))
        }
    }

    @Test("Focal hysteresis retains only challengers inside the fifteen-percent margin")
    func focalHysteresis() {
        let field = makeField(coreRadius: 20, maximumCellSize: CGSize(width: 40, height: 40))
        let incumbent = GravityField.Candidate(index: 1, frame: CGRect(x: 80, y: -10, width: 20, height: 20))
        let closeChallenger = GravityField.Candidate(index: 2, frame: CGRect(x: 70, y: -10, width: 20, height: 20))
        let clearChallenger = GravityField.Candidate(index: 3, frame: CGRect(x: 0, y: -10, width: 20, height: 20))

        #expect(field.focalCell(candidates: [incumbent, closeChallenger], incumbent: 1, cursor: .zero) == 1)
        #expect(field.focalCell(candidates: [incumbent, clearChallenger], incumbent: 1, cursor: .zero) == 3)
    }

    @Test("One spring step is finite and advances toward its target")
    func sharedSpringStep() {
        let step = GravityField.spring(position: 0, velocity: 0, target: 1, deltaTime: 1 / 60, angularFrequency: 12)
        #expect(step.position > 0 && step.position < 1)
        #expect(step.velocity > 0 && step.velocity.isFinite)
    }
}
