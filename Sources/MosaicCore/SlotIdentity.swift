import Foundation

/// A claim on one recycled render slot for one asset.
///
/// Handed out when a slot is assigned and captured by the async thumbnail
/// request. When the result eventually arrives, the token is checked against the
/// table; if the slot has been reassigned in the meantime the token is stale and
/// the result is dropped.
public struct SlotToken: Sendable, Equatable, Hashable {
    public let slot: Int
    public let assetID: String
    public let generation: UInt64

    public init(slot: Int, assetID: String, generation: UInt64) {
        self.slot = slot
        self.assetID = assetID
        self.generation = generation
    }
}

/// Tracks which asset each recycled layer currently shows.
///
/// The bug this exists to prevent: the wall recycles a small pool of layers over
/// a large library, so a layer is routinely reassigned while a thumbnail request
/// for its *previous* asset is still in flight. Without an identity check, that
/// late result paints the wrong photo into the slot — and because the wall is in
/// constant motion, it looks like a random flicker rather than an obvious bug.
///
/// Comparing the asset ID alone is not enough: a slot can be reassigned away from
/// an asset and back to it before the first request returns, and that first,
/// now-obsolete result would still match. The monotonic generation counter closes
/// that window.
public struct SlotTable: Sendable {
    private var assetIDs: [String?]
    private var generations: [UInt64]
    private var nextGeneration: UInt64 = 1

    public init(capacity: Int) {
        precondition(capacity >= 0, "capacity must be non-negative")
        assetIDs = Array(repeating: nil, count: capacity)
        generations = Array(repeating: 0, count: capacity)
    }

    public var capacity: Int { assetIDs.count }

    /// Bind `slot` to `assetID`, invalidating any token previously issued for it.
    @discardableResult
    public mutating func assign(slot: Int, assetID: String) -> SlotToken {
        precondition(assetIDs.indices.contains(slot), "slot \(slot) out of range")
        let generation = nextGeneration
        nextGeneration += 1
        assetIDs[slot] = assetID
        generations[slot] = generation
        return SlotToken(slot: slot, assetID: assetID, generation: generation)
    }

    /// Whether a result carrying this token may still be applied.
    public func isCurrent(_ token: SlotToken) -> Bool {
        guard assetIDs.indices.contains(token.slot) else { return false }
        return generations[token.slot] == token.generation
            && assetIDs[token.slot] == token.assetID
    }

    /// Release a slot back to the pool, invalidating outstanding tokens for it.
    public mutating func release(slot: Int) {
        precondition(assetIDs.indices.contains(slot), "slot \(slot) out of range")
        assetIDs[slot] = nil
        generations[slot] = nextGeneration
        nextGeneration += 1
    }

    public func assetID(inSlot slot: Int) -> String? {
        guard assetIDs.indices.contains(slot) else { return nil }
        return assetIDs[slot]
    }
}

/// What to do with a thumbnail that has just arrived.
///
/// `.opportunistic` delivery calls its handler more than once — a fast degraded
/// image first, then the full-quality one. Handlers must therefore be idempotent
/// and must never treat the first delivery as final, or the wall will keep the
/// blurry version forever.
public enum ThumbnailDisposition: Sendable, Equatable {
    /// Apply it, and keep the request open — a better version is still coming.
    case applyDegraded
    /// Apply it; this is the last delivery for this request.
    case applyFinal
    /// Drop it: the slot has moved on.
    case discardStale
    /// Drop it: PhotoKit reported a cancellation or error.
    case discardFailed
}

public enum ThumbnailArrival {
    /// Decide what a delivery means, given the current slot table.
    public static func disposition(
        token: SlotToken,
        in table: SlotTable,
        isDegraded: Bool,
        hasImage: Bool,
        wasCancelled: Bool
    ) -> ThumbnailDisposition {
        // Staleness is checked before success: a late result for a reassigned
        // slot is worthless even when it decoded perfectly.
        guard table.isCurrent(token) else { return .discardStale }
        guard !wasCancelled, hasImage else { return .discardFailed }
        return isDegraded ? .applyDegraded : .applyFinal
    }
}
