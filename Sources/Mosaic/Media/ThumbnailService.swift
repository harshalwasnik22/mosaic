import AppKit
import CoreGraphics
import Dispatch
import Foundation
import MosaicCore
import Photos

/// One delivery from a thumbnail request.
///
/// `.opportunistic` delivery calls its handler more than once, so a request is a
/// short stream rather than a single value: a degraded image arrives immediately
/// and the full-quality one follows.
enum ThumbnailDelivery: Sendable {
    case image(ThumbnailImage)
    /// PhotoKit could not produce an image from local data.
    ///
    /// `needsNetwork` is `PHPhotosErrorNetworkAccessRequired` — the asset exists
    /// but its full-size data lives only in iCloud. For the wall that is not an
    /// error (it keeps the instant placeholder); for the startup probe it is the
    /// signal the whole bucket size is chosen from.
    case unavailable(needsNetwork: Bool)
}

/// Turns asset identifiers into images.
///
/// An actor because PhotoKit result handlers arrive on arbitrary queues and this
/// owns mutable state — the cache, the in-flight window, the counters — that they
/// touch.
actor ThumbnailService {
    /// Which frozen request descriptor to use.
    ///
    /// The split is the reason the wall never stalls: only the tile under the
    /// cursor is allowed to reach the network.
    enum Bucket: String, Sendable {
        /// Every tile on the wall. Network access off, always.
        case wall
        /// The single tile under the cursor. Network access on.
        case focal
    }

    struct Stats: Sendable {
        var requested = 0
        var cacheHits = 0
        var imagesDelivered = 0
        var unavailable = 0
        var needingNetwork = 0
        var droppedForBackpressure = 0
        var cacheFlushes = 0
        var inFlight = 0
    }

    /// Starting value for the wall bucket, in pixels.
    ///
    /// Phase 0 measured a hard local-availability threshold on this machine: every
    /// asset sampled resolved locally at 352px and none at 384px. That sharpness
    /// points at a fixed PhotoKit policy tied to iCloud Optimize Storage, so this
    /// is a starting point, not a constant — `probeWallSize` replaces it with a
    /// measurement.
    static let defaultWallPixelSize: CGFloat = 352
    /// One tile, under the cursor, allowed to hit the network.
    static let focalPixelSize: CGFloat = 1024

    /// Descending ladder for the probe. It starts well above the value measured
    /// here so a Mac holding more local data gets the sharper bucket it deserves.
    static let probeLadder: [CGFloat] = [1024, 768, 512, 448, 384, 352, 320, 256]
    /// How long to wait for one probe request before calling the size unavailable.
    /// An iCloud-only asset with the network off can deliver its degraded
    /// placeholder and then never deliver anything else, so a timeout is required,
    /// not defensive.
    static let probeTimeout = Duration.seconds(3)

    /// Bound on concurrent PhotoKit requests. Beyond this, decode capacity is the
    /// bottleneck and extra requests only add latency to the ones that matter.
    static let maxInFlight = 24

    /// ~256 MB of decoded pixels, which with the ~600 MB overall RSS ceiling
    /// leaves room for the layer pool and everything else.
    static let cacheByteLimit = 256 * 1024 * 1024

    private let manager = PHCachingImageManager()
    private let cache = NSCache<NSString, CacheBox>()
    private var inFlight: [(ticket: UUID, requestID: PHImageRequestID)] = []
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    private(set) var wallPixelSize = ThumbnailService.defaultWallPixelSize
    private(set) var stats = Stats()

    /// Frozen request descriptors.
    ///
    /// `PHCachingImageManager` only serves a warmed image when the eventual
    /// request carries the *identical* target size, content mode and options — a
    /// mismatch silently redoes all the work. Building each descriptor exactly
    /// once, here, is what makes warming pay off at all.
    private let wallOptions: PHImageRequestOptions = {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        return options
    }()

    private let focalOptions: PHImageRequestOptions = {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return options
    }()

    init() {
        cache.totalCostLimit = Self.cacheByteLimit

        // NSCache evicts on its own cost limit, but not promptly enough when the
        // whole system is under pressure — and thumbnails are the largest thing
        // here that can be recreated on demand, so they should go first.
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .global(qos: .utility)
        )
        // Stored before the handler captures `self`: a nonisolated initializer may
        // not touch its own properties once `self` has escaped.
        pressureSource = source
        source.setEventHandler { [weak self] in
            Task { await self?.flushCacheUnderPressure() }
        }
        source.resume()
    }

    // MARK: - Bucket geometry

    private func pixelSize(for bucket: Bucket) -> CGSize {
        switch bucket {
        case .wall:  CGSize(width: wallPixelSize, height: wallPixelSize)
        case .focal: CGSize(width: Self.focalPixelSize, height: Self.focalPixelSize)
        }
    }

    private func options(for bucket: Bucket) -> PHImageRequestOptions {
        switch bucket {
        case .wall:  wallOptions
        case .focal: focalOptions
        }
    }

    // MARK: - Startup probe

    /// Finds the largest bucket size every sampled asset can satisfy *without the
    /// network*, and adopts it for the wall.
    ///
    /// This exists because the threshold is the single most machine-specific
    /// number in the design — it tracks the iCloud Optimize Storage policy, which
    /// differs per Mac and can change under the app. Measuring costs tens of
    /// milliseconds at startup and turns a brittle constant into a fact.
    ///
    /// The sample must be spread across the whole library, not taken from the
    /// head: recent photos are far likelier to still be local.
    @discardableResult
    func probeWallSize(sample: [MediaAsset]) async -> CGFloat {
        let identifiers = sample.map(\.id)
        guard !identifiers.isEmpty else { return wallPixelSize }
        let assets = Self.fetch(identifiers)
        guard !assets.isEmpty else { return wallPixelSize }

        for candidate in Self.probeLadder {
            var satisfiedLocally = true
            for asset in assets where satisfiedLocally {
                satisfiedLocally = await resolvesLocally(asset, at: candidate)
            }
            if satisfiedLocally {
                wallPixelSize = candidate
                return candidate
            }
        }

        // Nothing resolved locally at any size. The smallest bucket is then the
        // best available, and the instant degraded delivery carries the wall.
        wallPixelSize = Self.probeLadder[Self.probeLadder.count - 1]
        return wallPixelSize
    }

    private func resolvesLocally(_ asset: PHAsset, at pixelSize: CGFloat) async -> Bool {
        let probeOptions = PHImageRequestOptions()
        probeOptions.deliveryMode = .opportunistic
        probeOptions.resizeMode = .fast
        probeOptions.isNetworkAccessAllowed = false

        let stream = makeRequest(
            for: asset,
            targetSize: CGSize(width: pixelSize, height: pixelSize),
            options: probeOptions,
            cacheKey: nil
        )

        return await withTaskGroup(of: Bool?.self) { group in
            group.addTask {
                for await delivery in stream {
                    // Only a full-quality delivery counts. An earlier version of
                    // this check accepted any image, which passed on the degraded
                    // placeholder alone — every size would have looked local.
                    if case .image(let image) = delivery, !image.isDegraded { return true }
                    if case .unavailable = delivery { return false }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: Self.probeTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? false
        }
    }

    // MARK: - Requests

    /// Every delivery for one asset at one bucket.
    ///
    /// The caller decides what each delivery means for its own slot — this has no
    /// opinion about which layer asked. Abandoning the stream (breaking out of the
    /// loop, or cancelling the enclosing task) cancels the underlying PhotoKit
    /// request, which is what stops a tile that has drifted off screen from
    /// holding decode capacity it no longer needs.
    func deliveries(for assetID: String, bucket: Bucket) -> AsyncStream<ThumbnailDelivery> {
        let key = Self.cacheKey(assetID: assetID, bucket: bucket)
        if let cached = cache.object(forKey: key as NSString) {
            stats.cacheHits += 1
            let (stream, continuation) = AsyncStream.makeStream(of: ThumbnailDelivery.self)
            continuation.yield(.image(cached.image))
            continuation.finish()
            return stream
        }

        // ponytail: one identifier lookup per request. It is a single indexed row
        // in PhotoKit's store, and keeping 13.7k live PHAssets resident to avoid it
        // would cost more memory than it saves latency. Batch it if it ever shows
        // up on the request path.
        guard let asset = Self.fetch([assetID]).first else {
            stats.unavailable += 1
            let (stream, continuation) = AsyncStream.makeStream(of: ThumbnailDelivery.self)
            continuation.yield(.unavailable(needsNetwork: false))
            continuation.finish()
            return stream
        }

        return makeRequest(
            for: asset,
            targetSize: pixelSize(for: bucket),
            options: options(for: bucket),
            cacheKey: key
        )
    }

    /// The one request path. Everything above it decides *what* to ask for; this
    /// decides how a PhotoKit request becomes a stream, gets counted, stays within
    /// the in-flight bound, and is cancelled when the caller walks away.
    ///
    /// A `nil` cache key means "do not cache" — the probe asks for sizes that
    /// belong to no bucket, and caching them would evict real wall thumbnails.
    private func makeRequest(
        for asset: PHAsset,
        targetSize: CGSize,
        options: PHImageRequestOptions,
        cacheKey: String?
    ) -> AsyncStream<ThumbnailDelivery> {
        evictForBackpressure()
        stats.requested += 1

        let ticket = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ThumbnailDelivery.self)

        let requestID = manager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        ) { [weak self] image, info in
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
            let wasCancelled = (info?[PHImageCancelledKey] as? NSNumber)?.boolValue ?? false
            let error = info?[PHImageErrorKey] as? NSError

            guard let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                if !wasCancelled {
                    let needsNetwork = error?.domain == PHPhotosErrorDomain
                        && error?.code == PHPhotosError.networkAccessRequired.rawValue
                    continuation.yield(.unavailable(needsNetwork: needsNetwork))
                    Task { await self?.countUnavailable(needsNetwork: needsNetwork) }
                }
                // A degraded miss still leaves the real delivery to come; a
                // non-degraded one is the end of the request either way.
                if !isDegraded { continuation.finish() }
                return
            }

            let thumbnail = ThumbnailImage(cgImage: cgImage, isDegraded: isDegraded)
            continuation.yield(.image(thumbnail))
            if isDegraded { return }
            // Only the full-quality image is worth caching; the degraded one is
            // free to regenerate and would otherwise pin the good one out.
            Task { await self?.store(thumbnail, forKey: cacheKey) }
            continuation.finish()
        }

        inFlight.append((ticket: ticket, requestID: requestID))
        stats.inFlight = inFlight.count

        continuation.onTermination = { [weak self] _ in
            Task { await self?.retire(ticket: ticket, cancelling: true) }
        }
        return stream
    }

    // MARK: - Warming

    /// Pre-fetches a window of assets at the wall bucket.
    ///
    /// Only useful with the frozen descriptors above: warm with one set of options
    /// and request with another, and PhotoKit quietly does the work twice.
    func warm(assetIDs: [String], bucket: Bucket = .wall) {
        let assets = Self.fetch(assetIDs)
        guard !assets.isEmpty else { return }
        manager.startCachingImages(
            for: assets,
            targetSize: pixelSize(for: bucket),
            contentMode: .aspectFill,
            options: options(for: bucket)
        )
    }

    func stopWarming(assetIDs: [String], bucket: Bucket = .wall) {
        let assets = Self.fetch(assetIDs)
        guard !assets.isEmpty else { return }
        manager.stopCachingImages(
            for: assets,
            targetSize: pixelSize(for: bucket),
            contentMode: .aspectFill,
            options: options(for: bucket)
        )
    }

    // MARK: - Cache, backpressure, pressure

    private func store(_ image: ThumbnailImage, forKey key: String?) {
        stats.imagesDelivered += 1
        guard let key else { return }
        cache.setObject(CacheBox(image: image), forKey: key as NSString, cost: image.byteCost)
    }

    private func countUnavailable(needsNetwork: Bool) {
        stats.unavailable += 1
        if needsNetwork { stats.needingNetwork += 1 }
    }

    /// Drops the whole thumbnail cache on a system memory warning.
    ///
    /// Flushing to zero rather than to a floor is safe here because the visible
    /// layers hold their own `CGImage` references — the screen does not blank, the
    /// next off-screen tile just pays for a fresh decode.
    private func flushCacheUnderPressure() {
        cache.removeAllObjects()
        stats.cacheFlushes += 1
    }

    /// Keeps concurrent requests bounded by cancelling the *oldest* in flight.
    ///
    /// ponytail: oldest-first rather than the plan's "drop when the cell leaves
    /// the viewport". The oldest request is the one whose tile has had the most
    /// time to drift away, and this needs no viewport knowledge in a service that
    /// otherwise has none. Revisit if a stationary tile is ever seen losing its
    /// request to a burst.
    private func evictForBackpressure() {
        while inFlight.count >= Self.maxInFlight, let oldest = inFlight.first {
            manager.cancelImageRequest(oldest.requestID)
            inFlight.removeFirst()
            stats.droppedForBackpressure += 1
        }
        stats.inFlight = inFlight.count
    }

    private func retire(ticket: UUID, cancelling: Bool) {
        guard let position = inFlight.firstIndex(where: { $0.ticket == ticket }) else { return }
        if cancelling {
            manager.cancelImageRequest(inFlight[position].requestID)
        }
        inFlight.remove(at: position)
        stats.inFlight = inFlight.count
    }

    // MARK: - Plumbing

    private final class CacheBox {
        let image: ThumbnailImage
        init(image: ThumbnailImage) { self.image = image }
    }

    private static func cacheKey(assetID: String, bucket: Bucket) -> String {
        "\(assetID)#\(bucket.rawValue)"
    }

    private static func fetch(_ identifiers: [String]) -> [PHAsset] {
        guard !identifiers.isEmpty else { return [] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        for position in 0..<result.count {
            assets.append(result.object(at: position))
        }
        return assets
    }
}
