import CoreGraphics
import Foundation
import Testing
@testable import MosaicCore

/// A mix with every bucket represented, so a layout built from it exercises all
/// four aspects rather than whichever one a lopsided library happens to favour.
private let evenMix: [AspectBucket: Int] = [
    .portrait: 25, .square: 25, .landscape: 25, .wide: 25,
]

private func makeLayout(
    width: CGFloat = 1440,
    minimumHeight: CGFloat = 900,
    gap: CGFloat = 6,
    baseRowHeight: CGFloat = 160,
    weights: [AspectBucket: Int] = evenMix,
    seed: UInt64 = 20_260_807
) -> WallLayout {
    WallLayout(
        width: width,
        minimumHeight: minimumHeight,
        gap: gap,
        baseRowHeight: baseRowHeight,
        bucketWeights: weights,
        seed: seed
    )
}

/// Row widths run to four figures, so a relative tolerance is the honest one —
/// an absolute epsilon either passes trivially or fails on accumulated rounding.
private func isClose(_ a: CGFloat, _ b: CGFloat, tolerance: CGFloat = 1e-9) -> Bool {
    abs(a - b) <= tolerance * max(1, max(abs(a), abs(b)))
}

@Suite("Wall layout — justified rows on a torus")
struct WallLayoutTests {

    @Test("Culling matches a brute-force scan at and around every wrap seam")
    func cullingMatchesBruteForceAcrossWrapSeams() {
        let layout = makeLayout()
        let viewport = CGRect(x: -180, y: 100, width: 900, height: 500)
        let phases: [CGFloat] = [
            -layout.period.width - 0.01, -layout.period.width, -layout.period.width + 0.01,
            -0.01, 0, 0.01,
            layout.period.width - 0.01, layout.period.width, layout.period.width + 0.01,
            layout.period.width * 12.5,
        ]

        for phase in phases {
            let rowPhases = Array(repeating: phase, count: layout.rows.count)
            #expect(layout.visibleCells(in: viewport, rowPhases: rowPhases)
                    == bruteForceVisibleCells(layout: layout, viewport: viewport, rowPhases: rowPhases))
        }
    }

    @Test("Full-wrap detection fires once after a cell fully leaves, in either direction")
    func fullWrapDetection() {
        let layout = makeLayout()
        let viewport = CGRect(origin: .zero, size: layout.period)

        for row in layout.rows {
            for cell in row.cells {
                // Exactly one exit per traversal, in either direction. A cell that
                // travels a whole period leaves the viewport once and only once —
                // more than one would deal a fresh asset into a cell the user can
                // still see.
                #expect(exitCount(cell: cell.frame, viewport: viewport, period: layout.period.width, movingRight: true) == 1)
                #expect(exitCount(cell: cell.frame, viewport: viewport, period: layout.period.width, movingRight: false) == 1)

                // Still partly on screen: not an exit.
                #expect(!WallLayout.hasFullyExitedViewport(
                    previousFrame: cell.frame,
                    currentFrame: cell.frame.offsetBy(dx: cell.frame.width / 2, dy: 0),
                    viewport: viewport,
                    movingRight: true
                ))

                // The case the function's contract is really about: a cell that has
                // already left on the right and reappears on the left is the *same*
                // copy wrapping, not a second exit. Counting it would advance the
                // deck twice per period and skip an asset every lap.
                #expect(!WallLayout.hasFullyExitedViewport(
                    previousFrame: cell.frame.offsetBy(dx: layout.period.width, dy: 0),
                    currentFrame: cell.frame,
                    viewport: viewport,
                    movingRight: true
                ))
            }
        }
    }

    /// THE regression test. The first design computed widths from aspect and then
    /// normalised the widths to fill the row, which silently changed every aspect
    /// ratio on screen. Deriving height from the fit is what keeps this true.
    @Test("Every cell renders at exactly its bucket's aspect")
    func aspectsArePreservedExactly() {
        for row in makeLayout().rows {
            for cell in row.cells {
                #expect(isClose(cell.frame.width / cell.frame.height, cell.bucket.aspect),
                        "cell aspect \(cell.frame.width / cell.frame.height) != bucket \(cell.bucket.aspect)")
            }
        }
    }

    /// `n` gaps rather than `n - 1`: the gap across the wrap seam must be identical
    /// to the ones inside the row, or the seam shows as a stripe when the row drifts.
    @Test("Each row spans exactly the period width, counting the wrap-seam gap")
    func rowsSpanTheFullWidthIncludingTheSeam() {
        let gap: CGFloat = 6
        let layout = makeLayout(gap: gap)

        for row in layout.rows {
            let summedWidth = row.cells.reduce(CGFloat.zero) { $0 + $1.frame.width }
            let summedGaps = CGFloat(row.cells.count) * gap
            #expect(isClose(summedWidth + summedGaps, layout.period.width))
        }
    }

    @Test("Cells sit gap-apart within a row, and the seam gap matches")
    func horizontalSeamIsContinuous() {
        let gap: CGFloat = 6
        let layout = makeLayout(gap: gap)

        for row in layout.rows {
            #expect(row.cells.first?.frame.minX == 0)
            for (left, right) in zip(row.cells, row.cells.dropFirst()) {
                #expect(isClose(right.frame.minX - left.frame.maxX, gap))
            }
            // Wrapping puts the first cell of the next period at `period.width`.
            let seam = layout.period.width - (row.cells.last?.frame.maxX ?? 0)
            #expect(isClose(seam, gap))
        }
    }

    @Test("Vertical period is the sum of row heights plus one gap per row")
    func verticalPeriodIsDerived() {
        let gap: CGFloat = 6
        let layout = makeLayout(gap: gap)
        let expected = layout.rows.reduce(CGFloat.zero) { $0 + $1.height }
            + CGFloat(layout.rows.count) * gap

        #expect(isClose(layout.period.height, expected))
    }

    @Test("Rows stack gap-apart from the origin, and the last one wraps cleanly")
    func verticalSeamIsContinuous() {
        let gap: CGFloat = 6
        let layout = makeLayout(gap: gap)

        #expect(layout.rows.first?.y == 0)
        for (above, below) in zip(layout.rows, layout.rows.dropFirst()) {
            #expect(isClose(below.y - (above.y + above.height), gap))
        }
        let last = layout.rows[layout.rows.count - 1]
        #expect(isClose(layout.period.height - (last.y + last.height), gap))
    }

    @Test("A row's cells all sit at the row's own y and height")
    func cellsAgreeWithTheirRow() {
        for row in makeLayout().rows {
            for cell in row.cells {
                #expect(cell.frame.minY == row.y)
                #expect(cell.frame.height == row.height)
            }
        }
    }

    @Test("The torus covers at least the requested height")
    func coversTheViewport() {
        let layout = makeLayout(minimumHeight: 900)
        #expect(layout.period.height >= 900)
        #expect(layout.rows.count > 1)
    }

    /// The fill loop stops the moment a row would overflow its target, so the
    /// rendered height can never exceed the top of the jitter band. Without this,
    /// one unlucky row of narrow portraits could tower over the rest.
    @Test("No row exceeds the top of the jitter band")
    func rowHeightsStayWithinTheBand() {
        let base: CGFloat = 160
        for row in makeLayout(baseRowHeight: base).rows {
            #expect(row.height > 0)
            #expect(row.height <= base * (1 + WallLayout.rowHeightJitter) + 1e-9)
        }
    }

    @Test("The same seed reproduces the layout exactly; a different seed does not")
    func seedingIsReproducible() {
        #expect(makeLayout(seed: 7) == makeLayout(seed: 7))
        #expect(makeLayout(seed: 7) != makeLayout(seed: 8))
    }

    /// Weights come from the deck's real bucket counts, so a library with no
    /// panoramas must never be handed a wide cell it cannot fill.
    @Test("Only buckets with a non-zero weight are laid out")
    func zeroWeightBucketsNeverAppear() {
        let layout = makeLayout(weights: [.portrait: 3, .square: 0, .landscape: 1])
        let used = Set(layout.rows.flatMap { $0.cells.map(\.bucket) })
        #expect(used.isSubset(of: [.portrait, .landscape]))
        #expect(used.contains(.portrait))
    }

    @Test("An empty library yields an empty torus rather than a crash")
    func emptyWeightsProduceAnEmptyLayout() {
        let layout = makeLayout(weights: [:])
        #expect(layout.rows.isEmpty)
        #expect(layout.period == .zero)
        #expect(layout.cellCount == 0)
    }

    /// A window narrow enough to fit barely one tile is the case where an
    /// `n`-gap denominator could go negative and invert the row.
    @Test("A viewport barely wider than one tile still packs a valid row")
    func narrowViewportStaysValid() {
        let layout = makeLayout(width: 240, minimumHeight: 200, gap: 12, baseRowHeight: 160)
        #expect(!layout.rows.isEmpty)
        for row in layout.rows {
            #expect(row.height > 0)
            let summed = row.cells.reduce(CGFloat.zero) { $0 + $1.frame.width }
            #expect(isClose(summed + CGFloat(row.cells.count) * 12, 240))
        }
    }

    @Test("A zero gap is a legal wall")
    func zeroGapPacksFlush() {
        let layout = makeLayout(gap: 0)
        for row in layout.rows {
            let summed = row.cells.reduce(CGFloat.zero) { $0 + $1.frame.width }
            #expect(isClose(summed, layout.period.width))
        }
    }

    /// Both tiers have to occur, or "photos you took are shown larger" silently
    /// becomes "every row looks the same".
    @Test("Rows come in both prominence tiers")
    func rowsSplitAcrossBothTiers() {
        let tiers = Set(makeLayout(minimumHeight: 2000).rows.map(\.prominence))
        #expect(tiers == [.prominent, .ordinary])
    }

    /// Prominent rows are the taller ones — that is the entire mechanism by which
    /// a captured photo ends up bigger on the wall.
    @Test("Prominent rows are taller than ordinary ones on average")
    func prominentRowsAreTaller() {
        let rows = makeLayout(minimumHeight: 4000).rows
        let prominent = rows.filter { $0.prominence == .prominent }.map(\.height)
        let ordinary = rows.filter { $0.prominence == .ordinary }.map(\.height)

        let prominentMean = prominent.reduce(0, +) / CGFloat(prominent.count)
        let ordinaryMean = ordinary.reduce(0, +) / CGFloat(ordinary.count)
        #expect(prominentMean > ordinaryMean)
    }
}

private func bruteForceVisibleCells(
    layout: WallLayout,
    viewport: CGRect,
    rowPhases: [CGFloat]
) -> [WallLayout.VisibleCell] {
    var visible: [WallLayout.VisibleCell] = []
    for (rowIndex, row) in layout.rows.enumerated() {
        for (cellIndex, cell) in row.cells.enumerated() {
            for copy in -20...20 {
                let frame = cell.frame.offsetBy(dx: rowPhases[rowIndex] + CGFloat(copy) * layout.period.width, dy: 0)
                if frame.intersects(viewport) {
                    visible.append(WallLayout.VisibleCell(rowIndex: rowIndex, cellIndex: cellIndex, frame: frame))
                }
            }
        }
    }
    return visible.sorted { lhs, rhs in
        if lhs.rowIndex != rhs.rowIndex { return lhs.rowIndex < rhs.rowIndex }
        if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
        return lhs.cellIndex < rhs.cellIndex
    }
}

/// Walks one cell across a full period in 5pt steps and counts exit events.
///
/// One traversal, not several: a cell that keeps travelling in one direction
/// without the renderer's wrap leaves the viewport exactly once, so repeating the
/// walk would only multiply the same answer.
private func exitCount(cell: CGRect, viewport: CGRect, period: CGFloat, movingRight: Bool) -> Int {
    let step: CGFloat = movingRight ? 5 : -5
    var previousFrame = cell
    var phase: CGFloat = 0
    var count = 0
    repeat {
        phase += step
        let frame = cell.offsetBy(dx: phase, dy: 0)
        if WallLayout.hasFullyExitedViewport(
            previousFrame: previousFrame,
            currentFrame: frame,
            viewport: viewport,
            movingRight: movingRight
        ) {
            count += 1
        }
        previousFrame = frame
    } while abs(phase) < period
    return count
}

@Suite("Seeded generator")
struct SeededGeneratorTests {

    @Test("The same seed replays the same sequence")
    func reproducible() {
        var a = SeededGenerator(seed: 42)
        var b = SeededGenerator(seed: 42)
        let first = (0..<16).map { _ in a.next() }
        let second = (0..<16).map { _ in b.next() }
        #expect(first == second)
    }

    /// SplitMix64 was chosen partly because seed 0 is not a degenerate state for
    /// it, unlike the xorshift family.
    @Test("Seed 0 is not a degenerate state")
    func seedZeroProducesVariety() {
        var generator = SeededGenerator(seed: 0)
        let values = (0..<16).map { _ in generator.next() }
        #expect(Set(values).count == values.count)
        #expect(!values.contains(0))
    }

    @Test("Different seeds diverge")
    func differentSeedsDiffer() {
        var a = SeededGenerator(seed: 1)
        var b = SeededGenerator(seed: 2)
        #expect(a.next() != b.next())
    }
}
