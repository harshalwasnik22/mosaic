import CoreGraphics
import MosaicCore

/// One torus laid out and dealt: geometry from `WallLayout`, contents from
/// `RotationDeck`, resolved once so the view can stay dumb.
struct WallPlan {
    struct Tile: Identifiable {
        let id: Int
        let asset: MediaAsset
        let frame: CGRect
    }

    let tiles: [Tile]
    let rowCount: Int
    let period: CGSize

    static let empty = WallPlan(tiles: [], rowCount: 0, period: .zero)

    private init(tiles: [Tile], rowCount: Int, period: CGSize) {
        self.tiles = tiles
        self.rowCount = rowCount
        self.period = period
    }

    /// Row height rather than tile width, because the row is what the packer
    /// controls.
    ///
    /// Set by eye, between the 160pt Phase 2 measured with and the 118pt that
    /// proved too small: enough tiles for the void to read as a crowd parting,
    /// without shrinking any one photograph past being worth looking at.
    ///
    /// Sharpness is not the constraint in this range — at 140pt a landscape tile
    /// is 210pt wide, inside the 276pt median the probed 352px wall bucket
    /// delivers (`docs/phase-1-findings.md`), so tiles are still downscaled rather
    /// than stretched. The real ceiling on shrinking this is the layer pool:
    /// `effectiveLayerBound` grows as tiles shrink and clamps at 256.
    static let baseRowHeight: CGFloat = 140
    /// Set by eye, not derived. The packer counts `n` gaps per row rather than
    /// `n − 1`, so this is also the gap across the horizontal wrap seam — raising
    /// it widens the seam and the interior identically, which is what keeps the
    /// seam invisible.
    static let gap: CGFloat = 12
    /// Fixed, so a wall that looks wrong can be reproduced exactly.
    static let seed: UInt64 = 0x4D05_A1C0

    init(index: MediaIndex, viewport: CGSize, seed: UInt64 = WallPlan.seed) {
        // SwiftUI hands out a zero size on the first layout pass, and `WallLayout`
        // requires a positive width.
        guard viewport.width > 0, viewport.height > 0, !index.isEmpty else {
            self = .empty
            return
        }

        var deck = RotationDeck(assets: index.assets, seed: seed)
        let layout = WallLayout(
            width: viewport.width,
            minimumHeight: viewport.height,
            gap: Self.gap,
            baseRowHeight: Self.baseRowHeight,
            bucketWeights: deck.bucketWeights,
            seed: seed
        )

        var tiles: [Tile] = []
        tiles.reserveCapacity(layout.cellCount)
        for row in layout.rows {
            for cell in row.cells {
                guard let assetID = deck.next(bucket: cell.bucket, preferring: row.prominence),
                      let asset = index[assetID] else { continue }
                tiles.append(Tile(id: tiles.count, asset: asset, frame: cell.frame))
            }
        }

        self.init(tiles: tiles, rowCount: layout.rows.count, period: layout.period)
    }
}
