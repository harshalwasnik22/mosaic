import Foundation
import Testing
@testable import MosaicCore

private func makeAsset(
    _ id: String,
    kind: MediaKind = .image,
    width: Int = 3000,
    height: Int = 2000,
    favorite: Bool = false
) -> MediaAsset {
    MediaAsset(
        id: id,
        kind: kind,
        pixelWidth: width,
        pixelHeight: height,
        creationDate: Date(timeIntervalSince1970: 0),
        isFavorite: favorite,
        isUserLibrary: true,
        isScreenshot: false,
        hasLocation: true
    )
}

@Suite("Media asset")
struct MediaAssetTests {

    @Test("Aspect is width over height")
    func aspect() {
        #expect(makeAsset("a", width: 3000, height: 2000).aspect == 1.5)
        #expect(makeAsset("a", width: 2000, height: 3000).aspect < 1)
    }

    /// PhotoKit reports 0x0 for the occasional damaged asset. Row packing divides
    /// the row width by the summed aspect, so a zero here would produce an
    /// infinite row height — one broken tile must not break the row.
    @Test("A zero dimension falls back to square rather than producing 0 or infinity")
    func aspectSurvivesDamagedAssets() {
        #expect(makeAsset("a", width: 0, height: 2000).aspect == 1)
        #expect(makeAsset("a", width: 3000, height: 0).aspect == 1)
        #expect(makeAsset("a", width: 0, height: 0).aspect == 1)
    }
}

@Suite("Media index")
struct MediaIndexTests {

    @Test("Lookup by identifier finds the asset, and only a real one")
    func lookup() {
        let index = MediaIndex([makeAsset("a"), makeAsset("b"), makeAsset("c")])
        #expect(index["b"]?.id == "b")
        #expect(index["nope"] == nil)
        #expect(index.position(of: "c") == 2)
        #expect(index.count == 3)
    }

    @Test("Fetch order is preserved")
    func orderPreserved() {
        let index = MediaIndex([makeAsset("c"), makeAsset("a"), makeAsset("b")])
        #expect(index.assets.map(\.id) == ["c", "a", "b"])
    }

    @Test("Filters select on kind and favourites")
    func filtering() {
        let index = MediaIndex([
            makeAsset("photo", kind: .image),
            makeAsset("clip", kind: .video),
            makeAsset("starred", kind: .image, favorite: true),
        ])
        #expect(index.filtered(.all).count == 3)
        #expect(index.filtered(MediaFilter(kind: .video)).map(\.id) == ["clip"])
        #expect(index.filtered(MediaFilter(favoritesOnly: true)).map(\.id) == ["starred"])
        #expect(index.filtered(MediaFilter(kind: .video, favoritesOnly: true)).isEmpty)
    }

    /// The regression test for the Phase 0 sampling mistake: a head sample made
    /// the library look far more locally-available than it is, because recent
    /// photos are the ones iCloud keeps on disk. The probe's answer is only as
    /// good as the spread of its sample.
    @Test("An even sample spans the whole library, not its head")
    func sampleSpansLibrary() {
        let index = MediaIndex((0..<1000).map { makeAsset("asset-\($0)") })
        let sample = index.evenlySpacedSample(10)

        #expect(sample.count == 10)
        #expect(Set(sample.map(\.id)).count == 10, "samples must not repeat")

        let positions = sample.compactMap { index.position(of: $0.id) }
        #expect(positions == positions.sorted(), "sample must keep library order")
        #expect(positions.first! < 100)
        #expect(positions.last! >= 900, "the tail of the library must be sampled")
    }

    @Test("Sampling degenerate sizes is safe")
    func sampleEdgeCases() {
        let index = MediaIndex((0..<3).map { makeAsset("asset-\($0)") })
        #expect(index.evenlySpacedSample(0).isEmpty)
        #expect(index.evenlySpacedSample(-1).isEmpty)
        #expect(index.evenlySpacedSample(3).count == 3)
        #expect(index.evenlySpacedSample(99).count == 3, "asking for more than exists returns all")
        #expect(MediaIndex().evenlySpacedSample(5).isEmpty)
    }
}
