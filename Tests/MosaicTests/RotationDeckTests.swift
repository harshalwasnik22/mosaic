import CoreGraphics
import Foundation
import Testing
@testable import MosaicCore

/// `hasLocation` is what decides prominence, so it is the parameter these tests
/// actually vary; everything else is held at a plain user-library photo.
private func makeAsset(
    _ id: String,
    width: Int = 3000,
    height: Int = 2000,
    hasLocation: Bool = true,
    isScreenshot: Bool = false
) -> MediaAsset {
    MediaAsset(
        id: id,
        kind: .image,
        pixelWidth: width,
        pixelHeight: height,
        creationDate: Date(timeIntervalSince1970: 0),
        isFavorite: false,
        isUserLibrary: true,
        isScreenshot: isScreenshot,
        hasLocation: hasLocation
    )
}

/// `count` landscape assets, all prominent unless told otherwise.
private func makeAssets(_ count: Int, prefix: String = "a", hasLocation: Bool = true) -> [MediaAsset] {
    (0..<count).map { makeAsset("\(prefix)\($0)", hasLocation: hasLocation) }
}

@Suite("Aspect buckets")
struct AspectBucketTests {

    @Test("Each bucket's own aspect maps back to itself")
    func exactAspectsRoundTrip() {
        for bucket in AspectBucket.allCases {
            #expect(AspectBucket.nearest(to: bucket.aspect) == bucket)
        }
    }

    /// Nearest is measured as a ratio, not a difference. 1.25 sits exactly halfway
    /// between square and landscape on a number line, but crops less as landscape —
    /// which is the thing the user actually sees.
    @Test("Classification is nearest in ratio, not in difference")
    func nearestIsMultiplicative() {
        #expect(AspectBucket.nearest(to: 1.25) == .landscape)
        #expect(AspectBucket.nearest(to: 0.8) == .portrait)
        #expect(AspectBucket.nearest(to: 1.65) == .wide)
    }

    @Test("Aspects beyond the extremes clamp to the end buckets")
    func extremesClamp() {
        #expect(AspectBucket.nearest(to: 4.0) == .wide)      // panorama
        #expect(AspectBucket.nearest(to: 0.1) == .portrait)  // tall screenshot strip
    }

    /// PhotoKit reports 0x0 for damaged assets and division can hand this a NaN;
    /// a bucket must still come back, or one broken asset takes out a row.
    @Test("Degenerate aspects fall back to square")
    func degenerateAspectsAreSafe() {
        #expect(AspectBucket.nearest(to: 0) == .square)
        #expect(AspectBucket.nearest(to: -1) == .square)
        #expect(AspectBucket.nearest(to: .nan) == .square)
        #expect(AspectBucket.nearest(to: .infinity) == .square)
    }
}

@Suite("Prominence")
struct ProminenceTests {

    /// Phase 1 measured `likelyCaptured` true for 99.3% of the real library, so
    /// prominence keys off the verdict's reason instead. Location present is the
    /// 73% that reads as "you were there when this was taken".
    @Test("Only a located user-library asset is prominent")
    func locationIsTheDiscriminator() {
        #expect(Prominence(makeAsset("a", hasLocation: true).captureVerdict) == .prominent)
        #expect(Prominence(makeAsset("a", hasLocation: false).captureVerdict) == .ordinary)
        #expect(Prominence(makeAsset("a", isScreenshot: true).captureVerdict) == .ordinary)
    }

    @Test("The tiers are each other's fallback")
    func tiersAreComplementary() {
        #expect(Prominence.prominent.other == .ordinary)
        #expect(Prominence.ordinary.other == .prominent)
    }
}

@Suite("Rotation decks")
struct RotationDeckTests {

    @Test("Bucket weights count the whole library, by shape")
    func weightsMatchTheLibrary() {
        let deck = RotationDeck(
            assets: [
                makeAsset("l1", width: 3000, height: 2000),  // 1.50 landscape
                makeAsset("l2", width: 3000, height: 2000),
                makeAsset("p1", width: 2000, height: 3000),  // 0.66 portrait
                makeAsset("s1", width: 2000, height: 2000),  // 1.00 square
            ],
            seed: 1
        )
        #expect(deck.bucketWeights == [.landscape: 2, .portrait: 1, .square: 1])
    }

    /// The property the whole rotation scheme rests on: 55 tiles must be able to
    /// show 20,000 photos. Dealing the deck without reshuffling is what makes this
    /// exhaustive rather than merely probable.
    @Test("Every asset is reachable, exactly once per cycle")
    func everyAssetIsDealtBeforeAnyRepeats() {
        let assets = makeAssets(50)
        var deck = RotationDeck(assets: assets, seed: 99)

        let dealt = (0..<50).compactMap { _ in deck.next(bucket: .landscape, preferring: .prominent) }
        #expect(Set(dealt) == Set(assets.map(\.id)))
        #expect(dealt.count == 50)
    }

    @Test("Dealing past the end cycles rather than running dry")
    func deckCyclesForever() {
        var deck = RotationDeck(assets: makeAssets(10), seed: 5)
        let dealt = (0..<30).compactMap { _ in deck.next(bucket: .landscape, preferring: .prominent) }

        #expect(dealt.count == 30)
        var counts: [String: Int] = [:]
        for id in dealt { counts[id, default: 0] += 1 }
        #expect(counts.count == 10)
        #expect(counts.values.allSatisfy { $0 == 3 })
    }

    @Test("The same seed deals the same order; a different seed does not")
    func decksAreReproducible() {
        func deal(seed: UInt64) -> [String] {
            var deck = RotationDeck(assets: makeAssets(40), seed: seed)
            return (0..<40).compactMap { _ in deck.next(bucket: .landscape, preferring: .prominent) }
        }
        #expect(deal(seed: 3) == deal(seed: 3))
        #expect(deal(seed: 3) != deal(seed: 4))
    }

    @Test("A deck is shuffled, not handed back in fetch order")
    func decksAreShuffled() {
        let assets = makeAssets(60)
        var deck = RotationDeck(assets: assets, seed: 11)
        let dealt = (0..<60).compactMap { _ in deck.next(bucket: .landscape, preferring: .prominent) }
        #expect(dealt != assets.map(\.id))
    }

    @Test("A tier is drawn from only when it is the one asked for")
    func tiersAreSeparate() {
        var deck = RotationDeck(
            assets: makeAssets(5, prefix: "loc", hasLocation: true)
                  + makeAssets(5, prefix: "nodate", hasLocation: false),
            seed: 2
        )
        let prominent = (0..<5).compactMap { _ in deck.next(bucket: .landscape, preferring: .prominent) }
        let ordinary = (0..<5).compactMap { _ in deck.next(bucket: .landscape, preferring: .ordinary) }

        #expect(prominent.allSatisfy { $0.hasPrefix("loc") })
        #expect(ordinary.allSatisfy { $0.hasPrefix("nodate") })
    }

    /// A filter can easily leave a bucket with no prominent assets at all. A hole
    /// in the wall would be worse than a photo in a row taller than it merits.
    @Test("An empty tier falls back to the other rather than leaving a hole")
    func emptyTierFallsBack() {
        var deck = RotationDeck(assets: makeAssets(4, hasLocation: false), seed: 4)
        #expect(deck.next(bucket: .landscape, preferring: .prominent) != nil)
    }

    @Test("A bucket the library cannot fill deals nothing")
    func unknownBucketDealsNothing() {
        var deck = RotationDeck(assets: makeAssets(4), seed: 4)
        #expect(deck.next(bucket: .portrait, preferring: .prominent) == nil)
    }

    @Test("An empty library makes an empty deck")
    func emptyLibrary() {
        var deck = RotationDeck(assets: [], seed: 1)
        #expect(deck.isEmpty)
        #expect(deck.bucketWeights.isEmpty)
        #expect(deck.next(bucket: .square, preferring: .prominent) == nil)
    }
}

@Suite("Layout and decks together")
struct WallCompositionTests {

    /// The contract between the two halves: weights come from the deck, so every
    /// cell the layout produces is one the deck can actually fill. If this breaks,
    /// the wall renders holes.
    @Test("Every cell the layout asks for, the deck can fill")
    func layoutOnlyAsksForShapesTheDeckHas() {
        // Deliberately lopsided: portraits and squares only, no landscape or wide.
        let assets = (0..<200).map {
            makeAsset("a\($0)", width: 2000, height: $0.isMultiple(of: 2) ? 3000 : 2000)
        }
        var deck = RotationDeck(assets: assets, seed: 8)
        let layout = WallLayout(
            width: 1440,
            minimumHeight: 900,
            gap: 6,
            baseRowHeight: 160,
            bucketWeights: deck.bucketWeights,
            seed: 8
        )

        #expect(layout.cellCount > 0)
        for row in layout.rows {
            for cell in row.cells {
                #expect(deck.next(bucket: cell.bucket, preferring: row.prominence) != nil)
            }
        }
    }
}
