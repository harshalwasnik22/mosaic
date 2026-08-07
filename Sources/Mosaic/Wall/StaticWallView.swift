import MosaicCore
import SwiftUI

/// Phase 2's deliverable made visible: the justified-row torus with real
/// photographs in it, and **nothing else**. No drift, no gravity void, no camera,
/// no layer pool — those are Phase 3.
///
/// The separation is deliberate. Motion hides packing errors: a row that is two
/// points short or a tile whose aspect is subtly wrong is invisible once
/// everything is sliding, and obvious when it is still.
struct StaticWallView: View {
    let index: MediaIndex
    let indexRevision: Int
    let service: ThumbnailService

    @State private var plan = WallPlan.empty

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(plan.tiles) { tile in
                    ThumbnailTile(asset: tile.asset, service: service)
                        .frame(width: tile.frame.width, height: tile.frame.height)
                        .offset(x: tile.frame.minX, y: tile.frame.minY)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Rebuilding inside `body` would redraw the deck on every resize frame
            // and swap the photographs while the user drags the window edge.
            .task(id: PlanKey(viewport: proxy.size, indexRevision: indexRevision)) {
                plan = WallPlan(index: index, viewport: proxy.size)
            }
        }
        .clipped()
        .background(.black)
        .overlay(alignment: .bottomLeading) { caption }
    }

    /// The index can change without changing the viewport, while comparing it
    /// here would turn every body evaluation into a library-sized operation.
    private struct PlanKey: Equatable {
        let viewport: CGSize
        let indexRevision: Int
    }

    /// The numbers a static render exists to let you check by eye against the unit
    /// tests: how many rows fit, how many tiles that is, and the derived period.
    private var caption: some View {
        Text("\(plan.rowCount) rows · \(plan.tiles.count) tiles · "
             + "period \(Int(plan.period.width))×\(Int(plan.period.height))")
            .font(.system(.caption, design: .monospaced))
            .padding(6)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 6))
            .foregroundStyle(.white)
            .padding(10)
    }
}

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
    /// controls. At 160pt a landscape tile is 240pt wide — inside the 276pt median
    /// the probed 352px wall bucket actually delivers (`docs/phase-1-findings.md`),
    /// so tiles stay sharp instead of being upscaled.
    static let baseRowHeight: CGFloat = 160
    static let gap: CGFloat = 6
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
