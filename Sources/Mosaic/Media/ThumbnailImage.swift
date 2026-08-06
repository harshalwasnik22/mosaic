import CoreGraphics

/// The one and only `@unchecked Sendable` escape permitted in this codebase.
///
/// `CGImage` is immutable and documented as thread-safe, but Core Graphics
/// predates Swift concurrency and carries no `Sendable` conformance. Thumbnails
/// are produced off the main actor by PhotoKit and consumed on it by the
/// renderer, so they must cross an isolation boundary. Boxing that here keeps the
/// unsafety in one reviewable place rather than scattering `@unchecked` across
/// every call site that touches an image.
struct ThumbnailImage: @unchecked Sendable {
    let cgImage: CGImage
    /// True for the fast, low-resolution first delivery of an opportunistic
    /// request. A degraded image should be shown, but the request stays open —
    /// a full-quality delivery follows.
    let isDegraded: Bool

    init(cgImage: CGImage, isDegraded: Bool) {
        self.cgImage = cgImage
        self.isDegraded = isDegraded
    }

    var pixelWidth: Int { cgImage.width }
    var pixelHeight: Int { cgImage.height }

    /// Decoded byte cost, used to drive cost-based cache eviction.
    var byteCost: Int { cgImage.height * cgImage.bytesPerRow }
}
