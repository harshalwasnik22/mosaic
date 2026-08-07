import CoreGraphics
import Foundation

/// A reproducible generator.
///
/// `SystemRandomNumberGenerator` cannot be seeded, and every random choice the
/// wall makes — row rhythm, bucket mix, deck order — has to replay identically or
/// the layout is untestable and a visual bug is unreproducible. SplitMix64 is the
/// smallest generator with a decent distribution; nothing here is cryptographic.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The wall's geometry: justified rows tiling a torus, with no animation, no
/// PhotoKit and no window anywhere near it.
///
/// Justified packing derives each row's **height** from the fit, never its widths.
/// Computing widths from aspect and then normalising them to fill the row — the
/// obvious-looking approach — changes every aspect ratio it touches, which is the
/// packing bug this type exists to not have. Height falls out of the fit, widths
/// follow from height, and each cell's rendered aspect is exactly its bucket's.
///
/// Both wrap seams are gap-perfect by construction, so the renderer translates by
/// `period` and the repetition is invisible.
public struct WallLayout: Sendable, Equatable {

    public struct Cell: Sendable, Equatable {
        public let bucket: AspectBucket
        /// Torus space, origin at the top-left of one period.
        public let frame: CGRect
    }

    public struct Row: Sendable, Equatable {
        public let y: CGFloat
        public let height: CGFloat
        /// Which tier the renderer should fill this row's cells from. Taller rows
        /// hold fewer, larger tiles, which is how "you took this one" becomes
        /// visible without any special-casing in the packer.
        public let prominence: Prominence
        public let cells: [Cell]
    }

    /// A cell copy in screen coordinates. A torus cell can appear more than once
    /// when a viewport spans several periods, so its frame identifies that copy.
    public struct VisibleCell: Sendable, Equatable {
        public let rowIndex: Int
        public let cellIndex: Int
        public let frame: CGRect

        public init(rowIndex: Int, cellIndex: Int, frame: CGRect) {
            self.rowIndex = rowIndex
            self.cellIndex = cellIndex
            self.frame = frame
        }
    }

    public let rows: [Row]

    /// The wrap period. `width` is what was asked for; `height` is *derived* from
    /// the rows that fit, never preset — a preset vertical period could only be
    /// honoured by scaling rows, which would reintroduce the aspect bug.
    public let period: CGSize

    public var cellCount: Int { rows.reduce(0) { $0 + $1.cells.count } }

    /// Finds the currently visible copies without scanning an entire row for each
    /// period copy. `rowPhases` may be unbounded; wrapping is represented by the
    /// translated copies rather than by changing the layout's stable geometry.
    public func visibleCells(in viewport: CGRect, rowPhases: [CGFloat]) -> [VisibleCell] {
        precondition(rowPhases.count == rows.count, "rowPhases must contain one phase per row")
        guard !viewport.isEmpty, !viewport.isNull, period.width > 0 else { return [] }

        var visible: [VisibleCell] = []
        for (rowIndex, row) in rows.enumerated() {
            guard row.y < viewport.maxY, row.y + row.height > viewport.minY else { continue }
            let phase = rowPhases[rowIndex]
            precondition(phase.isFinite, "row phases must be finite")

            let firstCopy = Int(floor((viewport.minX - phase) / period.width)) - 1
            let lastCopy = Int(ceil((viewport.maxX - phase) / period.width)) + 1
            for copy in firstCopy...lastCopy {
                let offset = phase + CGFloat(copy) * period.width
                var cellIndex = Self.firstCellEnding(after: viewport.minX - offset, in: row.cells)
                while cellIndex < row.cells.count {
                    let cell = row.cells[cellIndex]
                    guard cell.frame.minX + offset <= viewport.maxX else { break }
                    let frame = cell.frame.offsetBy(dx: offset, dy: 0)
                    if frame.intersects(viewport) {
                        visible.append(VisibleCell(rowIndex: rowIndex, cellIndex: cellIndex, frame: frame))
                    }
                    cellIndex += 1
                }
            }
        }
        // Already ordered by (row, x): rows iterate in order, copies ascend, and a
        // copy's cells occupy a half-open period-wide span, so no cell of copy k can
        // start after one of copy k+1. Sorting here would be a guaranteed no-op —
        // the brute-force test is what holds the ordering to account.
        return visible
    }

    /// Reports the one frame where a moving cell has entirely cleared the viewport.
    /// Calling it with the cell's actual travel direction prevents a wrap reset from
    /// being mistaken for a recycle event.
    public static func hasFullyExitedViewport(
        previousFrame: CGRect,
        currentFrame: CGRect,
        viewport: CGRect,
        movingRight: Bool
    ) -> Bool {
        guard !currentFrame.intersects(viewport) else { return false }
        if movingRight {
            return previousFrame.minX < viewport.maxX && currentFrame.minX >= viewport.maxX
        }
        return previousFrame.maxX > viewport.minX && currentFrame.maxX <= viewport.minX
    }

    /// How far a row's target height may stray from the base. It only decides
    /// where a row ends; the rendered height comes from the fit.
    ///
    /// Internal rather than private so the test asserting the band can name it
    /// instead of restating 1.25 and drifting away from it.
    static let rowHeightJitter: CGFloat = 0.25

    public init(
        width: CGFloat,
        minimumHeight: CGFloat,
        gap: CGFloat,
        baseRowHeight: CGFloat,
        bucketWeights: [AspectBucket: Int],
        seed: UInt64
    ) {
        precondition(width > 0, "width must be positive")
        precondition(baseRowHeight > 0, "baseRowHeight must be positive")
        precondition(gap >= 0, "gap must be non-negative")

        // Fixed order so the seed reproduces the same mix, and zero-weight buckets
        // dropped so the layout never asks the deck for a shape the library has
        // none of.
        let weighted = AspectBucket.allCases.compactMap { bucket -> (bucket: AspectBucket, weight: Int)? in
            guard let weight = bucketWeights[bucket], weight > 0 else { return nil }
            return (bucket, weight)
        }
        guard !weighted.isEmpty else {
            rows = []
            period = .zero
            return
        }
        let totalWeight = weighted.reduce(0) { $0 + $1.weight }

        var generator = SeededGenerator(seed: seed)
        var rows: [Row] = []
        var y: CGFloat = 0

        repeat {
            let jitter = CGFloat.random(in: -Self.rowHeightJitter...Self.rowHeightJitter, using: &generator)
            let targetHeight = baseRowHeight * (1 + jitter)

            // `n` gaps, not `n - 1`: the gap across the horizontal wrap seam has to
            // match the gaps inside the row or the seam is a visible stripe.
            //
            // This terminates, and `available` stays positive: every added cell
            // raises the left side by at least `minAspect * targetHeight` while
            // lowering the right by only `gap`, so the loop exits after roughly
            // `width / (minAspect * targetHeight + gap)` cells — well before
            // `n * gap` could reach `width`.
            var buckets: [AspectBucket] = []
            var summedAspect: CGFloat = 0
            repeat {
                let bucket = Self.pick(weighted, totalWeight: totalWeight, using: &generator)
                buckets.append(bucket)
                summedAspect += bucket.aspect
            } while summedAspect * targetHeight < width - CGFloat(buckets.count) * gap

            let available = width - CGFloat(buckets.count) * gap
            let height = available / summedAspect

            var x: CGFloat = 0
            var cells: [Cell] = []
            cells.reserveCapacity(buckets.count)
            for bucket in buckets {
                let cellWidth = height * bucket.aspect
                cells.append(Cell(
                    bucket: bucket,
                    frame: CGRect(x: x, y: y, width: cellWidth, height: height)
                ))
                x += cellWidth + gap
            }

            rows.append(Row(
                y: y,
                height: height,
                prominence: jitter >= 0 ? .prominent : .ordinary,
                cells: cells
            ))
            y += height + gap
        } while y < minimumHeight

        self.rows = rows
        // Σ rowHeight + R·gap, accumulated above: every row contributes its height
        // and exactly one gap, so translating by this lands gap-on-gap.
        self.period = CGSize(width: width, height: y)
    }

    private static func pick(
        _ weighted: [(bucket: AspectBucket, weight: Int)],
        totalWeight: Int,
        using generator: inout SeededGenerator
    ) -> AspectBucket {
        var roll = Int.random(in: 0..<totalWeight, using: &generator)
        for entry in weighted {
            roll -= entry.weight
            if roll < 0 { return entry.bucket }
        }
        return weighted[weighted.count - 1].bucket
    }

    private static func firstCellEnding(after x: CGFloat, in cells: [Cell]) -> Int {
        var lowerBound = 0
        var upperBound = cells.count
        while lowerBound < upperBound {
            let middle = (lowerBound + upperBound) / 2
            if cells[middle].frame.maxX < x {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return lowerBound
    }
}
