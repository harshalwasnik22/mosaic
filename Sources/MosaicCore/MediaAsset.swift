import Foundation

/// What kind of media an asset holds.
///
/// `other` exists because a Photos library can also contain audio and, rarely,
/// assets of a type this build does not know about. Collapsing those into
/// `.image` would put a tile on the wall that can never produce a picture.
public enum MediaKind: String, Sendable, CaseIterable {
    case image
    case video
    case other
}

/// The core tier: everything the wall and the grid need in order to lay out and
/// sort the library, all of it free from `PHAsset` — no decode, no resource
/// fetch, no network.
///
/// Deliberately holds no PhotoKit types, so row packing, rotation decks and the
/// capture heuristic can be unit tested without a Photos library or a window.
public struct MediaAsset: Sendable, Identifiable, Equatable {
    /// `PHAsset.localIdentifier`.
    public let id: String
    public let kind: MediaKind
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let creationDate: Date?
    public let isFavorite: Bool
    /// `PHAsset.sourceType` contains `.typeUserLibrary` — not iTunes-synced and
    /// not somebody else's shared-stream asset.
    public let isUserLibrary: Bool
    public let isScreenshot: Bool
    public let hasLocation: Bool

    public init(
        id: String,
        kind: MediaKind,
        pixelWidth: Int,
        pixelHeight: Int,
        creationDate: Date?,
        isFavorite: Bool,
        isUserLibrary: Bool,
        isScreenshot: Bool,
        hasLocation: Bool
    ) {
        self.id = id
        self.kind = kind
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.creationDate = creationDate
        self.isFavorite = isFavorite
        self.isUserLibrary = isUserLibrary
        self.isScreenshot = isScreenshot
        self.hasLocation = hasLocation
    }

    /// Width over height.
    ///
    /// PhotoKit reports 0x0 for the occasional damaged asset. Justified row
    /// packing divides the row width by the summed aspect, so a zero here would
    /// yield an infinite row height rather than one obviously broken tile —
    /// square is the safe stand-in.
    public var aspect: Double {
        guard pixelWidth > 0, pixelHeight > 0 else { return 1 }
        return Double(pixelWidth) / Double(pixelHeight)
    }

    public var signals: AssetSignals {
        AssetSignals(
            isUserLibrary: isUserLibrary,
            isScreenshot: isScreenshot,
            hasLocation: hasLocation,
            hasCreationDate: creationDate != nil
        )
    }

    /// Why this asset is or isn't sized up on the wall — surfaced in the UI, so
    /// the sizing decision is explainable rather than mysterious.
    public var captureVerdict: CaptureVerdict { CaptureHeuristic.classify(signals) }

    public var likelyCaptured: Bool { captureVerdict.isCaptured }
}
