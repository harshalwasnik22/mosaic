import CoreGraphics
import Foundation

/// The four aspect ratios the wall is allowed to draw.
///
/// Quantizing is what makes the torus work. Layout geometry is built from the
/// *bucket* aspect rather than the asset's own, so a cell keeps its shape when the
/// asset inside it is swapped — otherwise every rotation would reflow the row and
/// the wall would visibly twitch. The small mismatch between a photo's true aspect
/// and its bucket is absorbed by aspect-fill cropping inside the tile.
public enum AspectBucket: String, Sendable, CaseIterable {
    case portrait
    case square
    case landscape
    case wide

    public var aspect: CGFloat {
        switch self {
        case .portrait:  return 0.66
        case .square:    return 1.0
        case .landscape: return 1.5
        case .wide:      return 1.78
        }
    }

    /// The bucket that crops this aspect least.
    ///
    /// Compared as a *ratio*, not a difference: how much of a photo a tile cuts off
    /// is multiplicative, so 1.25 belongs to landscape (1.5) rather than square,
    /// even though the two are equidistant on a number line. A panorama far beyond
    /// `wide` still lands in `wide` and is cropped hard — deliberate, because giving
    /// 4:1 its own bucket would put one freakishly wide tile in a row and squash
    /// everything beside it.
    public static func nearest(to aspect: CGFloat) -> AspectBucket {
        // PhotoKit reports 0x0 for the occasional damaged asset; `MediaAsset.aspect`
        // already substitutes square, and this is the same defence one level down.
        guard aspect > 0, aspect.isFinite else { return .square }
        return allCases.min {
            abs(log(aspect / $0.aspect)) < abs(log(aspect / $1.aspect))
        } ?? .square
    }
}

/// How much room an asset has earned on the wall.
///
/// Phase 1 measured the capture heuristic against the real library and found
/// `likelyCaptured` true for 99.3% of it — useless as a weighting signal. The
/// verdict's *reason* is the one that discriminates, splitting the same library
/// 73% with-location / 26% date-only (`docs/phase-1-findings.md` §2), so that is
/// what decides prominence here.
///
/// ponytail: two tiers, not the three the findings sketch. Screenshots and
/// synced assets — the third tier — are 0.7% of this library combined, too few to
/// change what the wall looks like. Split them out if a library shows up where
/// they are not a rounding error.
public enum Prominence: String, Sendable, CaseIterable {
    /// Very probably a photograph this user took: shown in the taller rows.
    case prominent
    case ordinary

    public init(_ verdict: CaptureVerdict) {
        switch verdict {
        case .captured(reason: .userLibraryWithLocation): self = .prominent
        default:                                          self = .ordinary
        }
    }

    public var other: Prominence { self == .prominent ? .ordinary : .prominent }
}

/// How ~55 tiles show a library of 20,000.
///
/// The torus holds only as many cells as fit the viewport, so without rotation the
/// same handful of photos would repeat forever. Each `(bucket, prominence)` pair
/// owns a shuffled deck; when a cell wraps fully off-screen the renderer draws the
/// next asset from the deck matching its cell, the geometry does not move, and the
/// whole library becomes reachable without the user ever witnessing a swap.
///
/// The shuffle is seeded so that a run replays exactly — a wall that cannot be
/// reproduced cannot be debugged or tested.
public struct RotationDeck: Sendable {

    private struct Key: Hashable {
        let bucket: AspectBucket
        let prominence: Prominence
    }

    private struct Pile {
        var ids: [String]
        var cursor: Int = 0
    }

    private var piles: [Key: Pile]

    /// How many assets fell into each bucket, for `WallLayout` to shape the torus
    /// with. Passing the real distribution is what keeps the layout from asking for
    /// a bucket the library cannot fill.
    public let bucketWeights: [AspectBucket: Int]

    public init(assets: [MediaAsset], seed: UInt64) {
        var grouped: [Key: [String]] = [:]
        var weights: [AspectBucket: Int] = [:]
        for asset in assets {
            let bucket = AspectBucket.nearest(to: CGFloat(asset.aspect))
            grouped[Key(bucket: bucket, prominence: Prominence(asset.captureVerdict)), default: []]
                .append(asset.id)
            weights[bucket, default: 0] += 1
        }

        var generator = SeededGenerator(seed: seed)
        var piles: [Key: Pile] = [:]
        // Fixed key order, because dictionary iteration order is not stable across
        // runs and each shuffle advances the same generator — iterating the
        // dictionary would make the seed reproduce a different deck every launch.
        for key in Self.orderedKeys {
            guard let ids = grouped[key] else { continue }
            piles[key] = Pile(ids: ids.shuffled(using: &generator))
        }

        self.piles = piles
        self.bucketWeights = weights
    }

    private static let orderedKeys: [Key] = AspectBucket.allCases.flatMap { bucket in
        Prominence.allCases.map { Key(bucket: bucket, prominence: $0) }
    }

    public var isEmpty: Bool { piles.isEmpty }

    /// The next asset for a cell of this shape, preferring the given tier.
    ///
    /// Falls back to the other tier rather than returning nothing: a filter can
    /// easily leave a bucket with no prominent assets at all, and a hole in the
    /// wall is worse than a photo in a row that is slightly taller than it merits.
    public mutating func next(bucket: AspectBucket, preferring prominence: Prominence) -> String? {
        draw(Key(bucket: bucket, prominence: prominence))
            ?? draw(Key(bucket: bucket, prominence: prominence.other))
    }

    /// Cycles rather than reshuffling on wrap, so the full deck is dealt before any
    /// asset repeats — that is what makes "every asset is eventually reachable"
    /// true rather than merely likely.
    private mutating func draw(_ key: Key) -> String? {
        guard var pile = piles[key], !pile.ids.isEmpty else { return nil }
        let id = pile.ids[pile.cursor]
        pile.cursor = (pile.cursor + 1) % pile.ids.count
        piles[key] = pile
        return id
    }
}
