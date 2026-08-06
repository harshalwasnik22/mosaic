import Foundation

/// A predicate over the core tier. Every field it reads is free from `PHAsset`,
/// so filtering never touches the network or a decode.
public struct MediaFilter: Sendable, Equatable {
    public var kind: MediaKind?
    public var favoritesOnly: Bool

    public init(kind: MediaKind? = nil, favoritesOnly: Bool = false) {
        self.kind = kind
        self.favoritesOnly = favoritesOnly
    }

    public static let all = MediaFilter()

    public func matches(_ asset: MediaAsset) -> Bool {
        if let kind, asset.kind != kind { return false }
        if favoritesOnly, !asset.isFavorite { return false }
        return true
    }
}

/// The ordered view of the library that the wall and the grid read from.
///
/// `PHFetchResult` is documented to load its contents lazily, and was observed to
/// do so well — but the plan treats that as favourable behaviour rather than an
/// architectural guarantee. This owns the ordering instead, so nothing downstream
/// breaks if PhotoKit behaves differently at 100k assets.
///
/// A value type rather than an actor: it is immutable once built, `Sendable` by
/// construction, and copy-on-write makes handing a snapshot to the renderer free.
/// An actor would only add an `await` to every lookup on the frame path.
///
/// ponytail: in-memory only. The core tier is ~13.7k small values here and
/// re-derives from PhotoKit in well under a second, so there is nothing yet worth
/// persisting. GRDB arrives with the enriched tier (Phase 6), whose EXIF reads are
/// expensive and can hit the network — that is the data that actually needs a
/// database.
public struct MediaIndex: Sendable, Equatable {
    /// Fetch order — newest first.
    public private(set) var assets: [MediaAsset]
    private let positions: [String: Int]

    public init(_ assets: [MediaAsset] = []) {
        self.assets = assets
        // First-wins on a duplicate identifier. PhotoKit does not hand out
        // duplicates, but if it ever did, first-wins keeps `position(of:)`
        // consistent with the order in `assets` rather than pointing elsewhere.
        positions = Dictionary(
            assets.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public var count: Int { assets.count }
    public var isEmpty: Bool { assets.isEmpty }

    /// O(1) lookup, because the renderer gets an asset *id* back from a slot token
    /// and has to resolve it while drawing.
    public subscript(id: String) -> MediaAsset? {
        positions[id].map { assets[$0] }
    }

    public func position(of id: String) -> Int? { positions[id] }

    public func filtered(_ filter: MediaFilter) -> [MediaAsset] {
        filter == .all ? assets : assets.filter(filter.matches)
    }

    /// Evenly spaced sample across the whole library.
    ///
    /// Used by the thumbnail probe, and it must not sample from the head: recent
    /// photos are far likelier to still be stored locally, so a head sample would
    /// flatter the local-availability measurement badly. Phase 0 lost a run to
    /// exactly that mistake.
    public func evenlySpacedSample(_ requested: Int) -> [MediaAsset] {
        guard requested > 0, !assets.isEmpty else { return [] }
        guard requested < assets.count else { return assets }
        let step = Double(assets.count) / Double(requested)
        return (0..<requested).map { assets[Int(Double($0) * step)] }
    }
}
