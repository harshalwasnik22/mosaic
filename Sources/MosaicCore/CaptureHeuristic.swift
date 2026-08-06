import Foundation

/// The signals the capture heuristic reads, lifted out of `PHAsset` into a plain
/// value type so the rule is testable without a Photos library.
///
/// Every field here is available from `PHAsset` for free — no decode, no resource
/// fetch, no network. That is the whole point: the wall needs this classification
/// at layout time, long before any EXIF enrichment has run.
public struct AssetSignals: Sendable, Equatable {
    /// `PHAsset.sourceType == .typeUserLibrary` — i.e. not iTunes-synced and not
    /// a shared-stream asset from someone else.
    public var isUserLibrary: Bool
    /// `PHAsset.mediaSubtypes.contains(.photoScreenshot)`
    public var isScreenshot: Bool
    /// `PHAsset.location != nil`
    public var hasLocation: Bool
    /// `PHAsset.creationDate != nil`
    public var hasCreationDate: Bool

    public init(
        isUserLibrary: Bool,
        isScreenshot: Bool,
        hasLocation: Bool,
        hasCreationDate: Bool
    ) {
        self.isUserLibrary = isUserLibrary
        self.isScreenshot = isScreenshot
        self.hasLocation = hasLocation
        self.hasCreationDate = hasCreationDate
    }
}

/// Why an asset was or wasn't classified as captured — surfaced in the UI so the
/// sizing decision is explainable ("shown larger because you took it") rather than
/// mysterious.
public enum CaptureVerdict: Sendable, Equatable {
    case captured(reason: Reason)
    case notCaptured(reason: Reason)

    public enum Reason: String, Sendable, Equatable {
        case userLibraryWithLocation = "in your library, with location data"
        case userLibraryWithDate     = "in your library, with a capture date"
        case screenshot              = "a screenshot"
        case notUserLibrary          = "synced or shared from elsewhere"
        case noCaptureMetadata       = "no location or capture date"
    }

    public var isCaptured: Bool {
        if case .captured = self { return true }
        return false
    }

    public var explanation: String {
        switch self {
        case .captured(let r):    return "Shown larger — \(r.rawValue)."
        case .notCaptured(let r): return "Shown smaller — \(r.rawValue)."
        }
    }
}

/// Decides whether an asset was probably taken by this user.
///
/// This is deliberately a **heuristic, not a fact**. EXIF camera presence — the
/// obvious-looking signal — is unreliable in both directions: images downloaded
/// from the web retain the original camera's metadata, while screenshots, scans,
/// edited exports and many videos carry none. So this rule uses only cheap,
/// structural signals, and the user can override it per asset.
///
/// Later EXIF enrichment *refines* this score; it is never a prerequisite.
public enum CaptureHeuristic {
    public static func classify(_ s: AssetSignals) -> CaptureVerdict {
        // A screenshot is never a capture, even though it lives in the user
        // library and has a creation date. Checked first because those other
        // signals would otherwise vote yes.
        if s.isScreenshot {
            return .notCaptured(reason: .screenshot)
        }
        guard s.isUserLibrary else {
            return .notCaptured(reason: .notUserLibrary)
        }
        if s.hasLocation {
            return .captured(reason: .userLibraryWithLocation)
        }
        if s.hasCreationDate {
            return .captured(reason: .userLibraryWithDate)
        }
        return .notCaptured(reason: .noCaptureMetadata)
    }

    /// Prefer `classify` when the answer drives *how much* rather than *whether*.
    ///
    /// Measured against the real library (13,664 assets, `docs/phase-1-findings.md`)
    /// this is true for **99.3%** of assets, because essentially every asset has a
    /// creation date. As a weighting signal it is therefore useless — the split
    /// worth using lives in the verdict's reason, which divides the same library
    /// 73% with-location / 26% date-only.
    public static func likelyCaptured(_ s: AssetSignals) -> Bool {
        classify(s).isCaptured
    }
}
