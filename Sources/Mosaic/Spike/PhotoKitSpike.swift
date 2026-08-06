import AppKit
import CoreGraphics
import Foundation
import MosaicCore
import Photos

/// Phase 0 spike: answers the questions that would invalidate the wall design
/// before any wall code is written.
///
/// 1. Does PhotoKit authorization work from a hand-assembled, self-signed bundle?
/// 2. Is `.limited` authorization even reachable on macOS?
/// 3. What does a local HEIC / iCloud-only / video / screenshot asset actually
///    cost to turn into a thumbnail?
/// 4. Does the slot-identity rule really reject a late thumbnail for a recycled
///    layer, against the real asynchronous API rather than a simulation?
@MainActor
final class PhotoKitSpike {
    private let log: SpikeLog

    /// The wall's thumbnail bucket, measured in Phase 0: 100% of this library is
    /// locally available at 352px, 0% at 384px. Treated as a starting value only —
    /// the shipping app must probe for it at startup, since the threshold likely
    /// tracks the iCloud Optimize Storage policy and may differ per machine.
    static let wallBucketPx: CGFloat = 352

    /// Survey sample size; override with MOSAIC_SPIKE_SAMPLE for a quicker or
    /// more thorough run.
    private let sampleSize = Int(
        ProcessInfo.processInfo.environment["MOSAIC_SPIKE_SAMPLE"] ?? ""
    ) ?? 300

    init(log: SpikeLog) {
        self.log = log
    }

    /// One delivery from a thumbnail request. Deliberately carries no image —
    /// `NSImage` is not `Sendable` and the spike only needs the facts about it.
    struct Delivery: Sendable {
        let elapsed: Duration
        let hasImage: Bool
        let isDegraded: Bool
        let inCloud: Bool
        let cancelled: Bool
        let errorText: String?
        let pixelSize: CGSize?

        var ms: String {
            String(format: "%.0fms", Double(elapsed.components.attoseconds) / 1e15
                   + Double(elapsed.components.seconds) * 1000)
        }
    }

    // MARK: - Entry point

    func run() async {
        log.heading("Phase 0 spike — environment")
        log.info("bundle: \(Bundle.main.bundleIdentifier ?? "<none>")")
        log.info("bundle path: \(Bundle.main.bundlePath)")
        if Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil {
            log.pass("NSPhotoLibraryUsageDescription present")
        } else {
            log.fail("NSPhotoLibraryUsageDescription MISSING — PhotoKit will terminate the app")
        }

        let status = await checkAuthorization()
        guard status == .authorized || status == .limited else {
            log.fail("Not authorized; remaining checks skipped.")
            log.finish()
            return
        }

        reportLimitedFinding(status)

        let assets = fetchAll()
        log.info("assets visible to the app: \(assets.count)")
        guard assets.count > 0 else {
            log.warn("Library is empty — thumbnail checks skipped.")
            log.finish()
            return
        }

        let reps = await findRepresentatives(in: assets)
        await measureRepresentatives(reps)
        // 768px is the size Phase 0 rejected — kept as context.
        await surveyLocalAvailability(in: assets, sampleSize: sampleSize / 2,
                                      targetPx: 768, isWallBucket: false)
        // 352px is the chosen wall bucket; this one carries the verdict.
        await surveyLocalAvailability(in: assets, sampleSize: sampleSize,
                                      targetPx: Self.wallBucketPx, isWallBucket: true)
        await surveySizeThresholds(in: assets, sampleSize: 60)
        await staleCallbackCheck(in: assets)

        log.finish()
    }

    // MARK: - 1. Authorization

    private func checkAuthorization() async -> PHAuthorizationStatus {
        log.heading("Authorization")
        let before = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        log.info("status before request: \(describe(before))")

        let after = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        log.info("status after request:  \(describe(after))")

        switch after {
        case .authorized: log.pass("Full library access granted")
        case .limited:    log.warn("Limited access granted — see the .limited finding below")
        case .denied:     log.fail("Denied — reset with: tccutil reset Photos com.harshalwasnik.mosaic")
        case .restricted: log.fail("Restricted by policy")
        case .notDetermined: log.fail("Still notDetermined — the prompt never appeared")
        @unknown default: log.fail("Unknown status")
        }
        return after
    }

    /// The plan flagged this as needing a spike rather than an assumption:
    /// `presentLimitedLibraryPicker(from:)` is documented against a
    /// `UIViewController` and has no AppKit counterpart, so if `.limited` is
    /// reachable on macOS there would be no supported way to let the user revise
    /// their selection from inside the app.
    private func reportLimitedFinding(_ status: PHAuthorizationStatus) {
        log.heading("`.limited` authorization on macOS")
        if status == .limited {
            log.warn("REACHED .limited on macOS — the app must handle it.")
            log.warn("No AppKit presentLimitedLibraryPicker exists; the only supported")
            log.warn("path to revise the selection is System Settings > Privacy > Photos.")
        } else {
            log.pass("Not in .limited state this run.")
            log.info("PHPhotoLibrary.presentLimitedLibraryPicker(from:) takes a UIViewController")
            log.info("and has no AppKit overload, so if .limited is ever reached the degraded")
            log.info("state is: show an in-app notice deep-linking to System Settings.")
        }
    }

    // MARK: - 2. Representative assets

    struct Representatives {
        var localHEIC: PHAsset?
        var iCloudOnly: PHAsset?
        var video: PHAsset?
        var screenshot: PHAsset?
        var fallback: PHAsset?
    }

    private func fetchAll() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return PHAsset.fetchAssets(with: options)
    }

    private func findRepresentatives(in assets: PHFetchResult<PHAsset>) async -> Representatives {
        log.heading("Finding representative assets")
        var reps = Representatives()
        reps.fallback = assets.firstObject

        // Cheap structural pass first — these need no request at all.
        let scanLimit = min(assets.count, 2000)
        for i in 0..<scanLimit {
            let asset = assets.object(at: i)
            if reps.video == nil, asset.mediaType == .video {
                reps.video = asset
            }
            if reps.screenshot == nil, asset.mediaSubtypes.contains(.photoScreenshot) {
                reps.screenshot = asset
            }
            if reps.localHEIC == nil, asset.mediaType == .image, isHEIC(asset) {
                reps.localHEIC = asset
            }
            if reps.video != nil && reps.screenshot != nil && reps.localHEIC != nil { break }
        }
        log.info("structural scan over \(scanLimit) asset(s)")
        log.info("HEIC: \(reps.localHEIC != nil ? "found" : "none")  "
                 + "video: \(reps.video != nil ? "found" : "none")  "
                 + "screenshot: \(reps.screenshot != nil ? "found" : "none")")

        // iCloud-only can only be detected by asking. Critically, this probe must
        // use the WALL's thumbnail size: PhotoKit serves small thumbnails from a
        // local cache, so a 128px probe reports almost everything as local while
        // the same asset at 768px turns out to need the network. Probing small
        // was the reason an earlier run of this spike found "no iCloud assets" in
        // a library that is full of them.
        let probeLimit = min(assets.count, 40)
        let step = max(1, assets.count / probeLimit)
        for i in Swift.stride(from: 0, to: assets.count, by: step).prefix(probeLimit) {
            let asset = assets.object(at: i)
            let deliveries = await collect(
                asset: asset, targetSize: CGSize(width: 768, height: 768),
                allowNetwork: false, timeout: .seconds(5)
            )
            if classify(deliveries) == .networkRequired {
                reps.iCloudOnly = asset
                break
            }
        }
        log.info("iCloud-only: \(reps.iCloudOnly != nil ? "found" : "none in sample")")
        return reps
    }

    private func isHEIC(_ asset: PHAsset) -> Bool {
        PHAssetResource.assetResources(for: asset).contains { r in
            let uti = r.uniformTypeIdentifier.lowercased()
            return uti.contains("heic") || uti.contains("heif")
        }
    }

    // MARK: - 3. Thumbnail latency

    private func measureRepresentatives(_ reps: Representatives) async {
        log.heading("Thumbnail latency (wall bucket, 768px, network disabled)")
        let wallSize = CGSize(width: 768, height: 768)

        let cases: [(String, PHAsset?)] = [
            ("local HEIC", reps.localHEIC),
            ("iCloud-only", reps.iCloudOnly),
            ("video", reps.video),
            ("screenshot", reps.screenshot),
            ("first asset", reps.fallback),
        ]

        for (label, asset) in cases {
            guard let asset else {
                log.warn("\(label): not available in this library")
                continue
            }
            let deliveries = await collect(
                asset: asset, targetSize: wallSize,
                allowNetwork: false, timeout: .seconds(5)
            )
            report(label: label, asset: asset, deliveries: deliveries)
        }
    }

    /// How an asset resolved at the wall's thumbnail size with no network.
    enum LocalOutcome: String {
        /// A full-quality image was produced from local data. The good case.
        case localFinal      = "local final image"
        /// Only the degraded placeholder is local; the real image needs the network.
        case networkRequired = "NETWORK REQUIRED (iCloud-optimized)"
        /// Degraded only, but PhotoKit did not say why.
        case degradedOnly    = "degraded only, no final"
        /// Nothing arrived before the timeout.
        case noDelivery      = "no delivery"
    }

    private func classify(_ deliveries: [Delivery]) -> LocalOutcome {
        guard !deliveries.isEmpty else { return .noDelivery }
        if deliveries.contains(where: { !$0.isDegraded && $0.hasImage }) { return .localFinal }
        // PHPhotosErrorNetworkAccessRequired == 3164.
        if deliveries.contains(where: { ($0.errorText ?? "").contains("3164") }) {
            return .networkRequired
        }
        if deliveries.contains(where: { $0.hasImage }) { return .degradedOnly }
        return .noDelivery
    }

    private func report(label: String, asset: PHAsset, deliveries: [Delivery]) {
        let dims = "\(asset.pixelWidth)x\(asset.pixelHeight)"
        let outcome = classify(deliveries)
        let summary = deliveries.map { d in
            "\(d.isDegraded ? "degraded" : "final") \(d.ms)\(d.hasImage ? "" : " [no image]")"
        }.joined(separator: ", ")
        log.info("\(label) [\(dims)]: \(summary.isEmpty ? "—" : summary)")

        // Judge on the FINAL delivery only. An earlier version of this check
        // counted "any delivery had an image", which reported success for an
        // asset whose full-quality fetch had actually failed — the degraded
        // placeholder alone was enough to make it look fine.
        switch outcome {
        case .localFinal:
            log.pass("\(label): full-quality image available locally — no stall")
        case .networkRequired:
            log.warn("\(label): only a placeholder is local; the real image needs iCloud")
        case .degradedOnly:
            log.warn("\(label): degraded only, no final and no error given")
        case .noDelivery:
            log.fail("\(label): NO delivery within timeout — this would stall the wall")
        }

        if let err = deliveries.compactMap(\.errorText).first {
            log.info("\(label): \(err)")
        }
        if deliveries.count > 1 {
            log.pass("\(label): confirms multi-delivery — handlers must be idempotent")
        }
    }

    /// The decisive Phase 0 measurement: at the wall's own thumbnail size, with
    /// the network off, what share of the library can actually produce a picture?
    ///
    /// This has to be sampled across the whole library, not the first N assets:
    /// recent photos are far likelier to still be local, so a head sample would
    /// flatter the result badly.
    private func surveyLocalAvailability(
        in assets: PHFetchResult<PHAsset>,
        sampleSize: Int,
        targetPx: CGFloat,
        isWallBucket: Bool
    ) async {
        log.heading("Local availability survey (\(Int(targetPx))px, network disabled)")
        let count = assets.count
        let n = min(sampleSize, count)
        guard n > 0 else { return }
        let step = max(1, count / n)

        var tally: [LocalOutcome: Int] = [:]
        var finalLatencies: [Double] = []
        var sampled = 0

        for i in Swift.stride(from: 0, to: count, by: step) {
            guard sampled < n else { break }
            sampled += 1
            let asset = assets.object(at: i)
            let deliveries = await collect(
                asset: asset,
                targetSize: CGSize(width: targetPx, height: targetPx),
                allowNetwork: false,
                timeout: .seconds(5)
            )
            let outcome = classify(deliveries)
            tally[outcome, default: 0] += 1
            if outcome == .localFinal,
               let d = deliveries.last(where: { !$0.isDegraded && $0.hasImage }) {
                finalLatencies.append(
                    Double(d.elapsed.components.seconds) * 1000
                    + Double(d.elapsed.components.attoseconds) / 1e15
                )
            }
        }

        log.info("sampled \(sampled) of \(count) assets, evenly spaced (every \(step))")
        for outcome in [LocalOutcome.localFinal, .networkRequired, .degradedOnly, .noDelivery] {
            let c = tally[outcome] ?? 0
            guard c > 0 else { continue }
            let pct = Double(c) / Double(sampled) * 100
            log.info(String(format: "%5.1f%%  %@ (%d)", pct, outcome.rawValue, c))
        }

        if !finalLatencies.isEmpty {
            let sorted = finalLatencies.sorted()
            func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))] }
            log.info(String(format: "local decode latency: p50 %.0fms  p95 %.0fms  max %.0fms",
                            pct(0.50), pct(0.95), sorted.last ?? 0))
        }

        let localPct = Double(tally[.localFinal] ?? 0) / Double(sampled) * 100
        let cloudPct = Double(tally[.networkRequired] ?? 0) / Double(sampled) * 100

        // Only the wall bucket carries a verdict. The larger size is measured for
        // context — it is the size Phase 0 rejected, so reporting its failure as a
        // spike failure would make every future run look broken.
        guard isWallBucket else {
            log.info(String(format: "%.0f%% would need the network at this size — "
                            + "context only, not the wall bucket.", cloudPct))
            return
        }
        if cloudPct >= 10 {
            log.fail(String(format: "%.0f%% of the library needs the network at the WALL bucket.",
                            cloudPct))
            log.fail("The wall would show placeholders in motion. Re-run the size sweep:")
            log.fail("the locally-available threshold has moved and the bucket must follow it.")
        } else {
            log.pass(String(format: "%.0f%% locally renderable at the wall bucket (%.0fpx).",
                            localPct, targetPx))
        }
    }

    /// If most of the library needs the network at 768px, the next question is
    /// whether it needs the network at *any* useful size, or whether PhotoKit is
    /// holding a local copy that is merely smaller.
    ///
    /// The answer decides the fix: a smaller wall bucket (cheap, no redesign) vs.
    /// biasing rotation toward local assets and fetching on demand (a real design
    /// change that has to land before the wall is built).
    private func surveySizeThresholds(
        in assets: PHFetchResult<PHAsset>,
        sampleSize: Int
    ) async {
        log.heading("Largest locally-available size (network disabled)")
        // A fine ladder: 256 succeeded and 384 failed for every asset in a coarser
        // sweep, which points at a fixed local derivative rather than a gradient.
        // These steps locate its actual edge, because that edge is the wall's
        // maximum sharp tile size.
        let sizes: [CGFloat] = [768, 512, 448, 384, 352, 320, 288, 256, 224, 160]
        let count = assets.count
        let n = min(sampleSize, count)
        guard n > 0 else { return }
        let step = max(1, count / n)

        var largestLocal: [CGFloat: Int] = [:]
        var noneLocal = 0
        var placeholderSizes: [String: Int] = [:]
        var deliveredSizes: [String: Int] = [:]
        var deliveredMaxDimension: [Int] = []
        var examined = 0

        for i in Swift.stride(from: 0, to: count, by: step) {
            guard examined < n else { break }
            let asset = assets.object(at: i)

            // Only assets that fail at the wall bucket are interesting here.
            let atWall = await collect(
                asset: asset, targetSize: CGSize(width: 768, height: 768),
                allowNetwork: false, timeout: .seconds(5)
            )
            guard classify(atWall) == .networkRequired else { continue }
            examined += 1

            // Record what the degraded placeholder actually is — that is the
            // local cache resolution, stated directly rather than inferred.
            if let deg = atWall.first(where: { $0.isDegraded && $0.hasImage }),
               let s = deg.pixelSize {
                let key = "\(Int(s.width))x\(Int(s.height))"
                placeholderSizes[key, default: 0] += 1
            }

            var found: CGFloat? = nil
            for size in sizes where size < 768 {
                let d = await collect(
                    asset: asset, targetSize: CGSize(width: size, height: size),
                    allowNetwork: false, timeout: .seconds(5)
                )
                if classify(d) == .localFinal {
                    found = size
                    // The requested size is a bound, not what was delivered.
                    // Record the real pixel dimensions: that is the ceiling on
                    // how large a wall tile can be before it visibly softens.
                    if let f = d.last(where: { !$0.isDegraded && $0.hasImage }),
                       let s = f.pixelSize {
                        deliveredSizes["\(Int(s.width))x\(Int(s.height))", default: 0] += 1
                        deliveredMaxDimension.append(Int(max(s.width, s.height)))
                    }
                    break
                }
            }
            if let f = found { largestLocal[f, default: 0] += 1 } else { noneLocal += 1 }
        }

        guard examined > 0 else {
            log.pass("No network-required assets in this sample — nothing to investigate.")
            return
        }
        log.info("examined \(examined) network-required asset(s)")
        for size in sizes.sorted(by: >) {
            guard let c = largestLocal[size] else { continue }
            log.info(String(format: "%5.1f%%  largest local size = %.0fpx (%d)",
                            Double(c) / Double(examined) * 100, size, c))
        }
        if noneLocal > 0 {
            log.info(String(format: "%5.1f%%  no local final at any tested size (%d)",
                            Double(noneLocal) / Double(examined) * 100, noneLocal))
        }
        for (dims, c) in placeholderSizes.sorted(by: { $0.value > $1.value }).prefix(3) {
            log.info("instant placeholder delivered at \(dims) (\(c)x)")
        }
        for (dims, c) in deliveredSizes.sorted(by: { $0.value > $1.value }).prefix(5) {
            log.info("local copy delivered at \(dims) (\(c)x)")
        }
        if !deliveredMaxDimension.isEmpty {
            let sorted = deliveredMaxDimension.sorted()
            log.info("local copy max dimension: min \(sorted.first!)px, "
                     + "median \(sorted[sorted.count / 2])px, max \(sorted.last!)px")
            log.info("=> a wall tile stays sharp up to ~\(sorted[sorted.count / 2] / 2)pt on a 2x display")
        }
    }

    // MARK: - 4. Stale callback against the real API

    /// Issues a request for asset A, immediately reassigns the slot to asset B,
    /// and asserts the late result for A is classified `.discardStale`.
    private func staleCallbackCheck(in assets: PHFetchResult<PHAsset>) async {
        log.heading("Recycled-layer stale callback (live PhotoKit)")
        guard assets.count >= 2 else {
            log.warn("Need at least 2 assets; skipped.")
            return
        }
        let a = assets.object(at: 0)
        let b = assets.object(at: 1)

        var table = SlotTable(capacity: 1)
        let tokenA = table.assign(slot: 0, assetID: a.localIdentifier)

        // Start A's request, then reassign the slot before it can complete.
        async let deliveriesA = collect(
            asset: a, targetSize: CGSize(width: 768, height: 768),
            allowNetwork: false, timeout: .seconds(5)
        )
        table.assign(slot: 0, assetID: b.localIdentifier)
        let results = await deliveriesA

        guard let last = results.last else {
            log.warn("A produced no delivery; check inconclusive.")
            return
        }
        let disposition = ThumbnailArrival.disposition(
            token: tokenA, in: table,
            isDegraded: last.isDegraded,
            hasImage: last.hasImage,
            wasCancelled: last.cancelled
        )
        if disposition == .discardStale {
            log.pass("Late result for A rejected as stale after slot reassigned to B")
        } else {
            log.fail("Late result for A was \(disposition) — the wrong photo would paint")
        }

        // And the control: a token that is still current must be accepted.
        var table2 = SlotTable(capacity: 1)
        let tokenB = table2.assign(slot: 0, assetID: b.localIdentifier)
        let resultsB = await collect(
            asset: b, targetSize: CGSize(width: 768, height: 768),
            allowNetwork: false, timeout: .seconds(5)
        )
        if let lastB = resultsB.last {
            let d = ThumbnailArrival.disposition(
                token: tokenB, in: table2,
                isDegraded: lastB.isDegraded, hasImage: lastB.hasImage,
                wasCancelled: lastB.cancelled
            )
            if d == .applyFinal || d == .applyDegraded {
                log.pass("Current token accepted (\(d)) — the check is not vacuous")
            } else {
                log.fail("Current token was \(d) — rejection logic is too aggressive")
            }
        }
    }

    // MARK: - Request plumbing

    /// Collects every delivery for one request, with a hard timeout.
    ///
    /// A timeout is mandatory, not defensive: an iCloud-only asset requested with
    /// the network disabled can deliver a degraded placeholder and then simply
    /// never deliver a final image, so awaiting completion would hang forever.
    private func collect(
        asset: PHAsset,
        targetSize: CGSize,
        allowNetwork: Bool,
        timeout: Duration
    ) async -> [Delivery] {
        let stream = Self.deliveries(
            for: asset, targetSize: targetSize, allowNetwork: allowNetwork
        )
        return await withTaskGroup(of: [Delivery]?.self) { group in
            group.addTask {
                var acc: [Delivery] = []
                for await d in stream { acc.append(d) }
                return acc
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    /// Bridges PhotoKit's multi-call result handler to an `AsyncStream`.
    ///
    /// `nonisolated` and `static` on purpose: the result handler runs on an
    /// arbitrary queue, so it must not capture the `@MainActor` spike object.
    /// It captures only the `Sendable` continuation and yields `Sendable` facts.
    nonisolated private static func deliveries(
        for asset: PHAsset,
        targetSize: CGSize,
        allowNetwork: Bool
    ) -> AsyncStream<Delivery> {
        let (stream, continuation) = AsyncStream.makeStream(of: Delivery.self)

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = allowNetwork

        let clock = ContinuousClock()
        let start = clock.now

        let requestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        ) { image, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
            let inCloud = (info?[PHImageResultIsInCloudKey] as? NSNumber)?.boolValue ?? false
            let cancelled = (info?[PHImageCancelledKey] as? NSNumber)?.boolValue ?? false
            let errorText = (info?[PHImageErrorKey] as? NSError)?.localizedDescription
            // Only Sendable facts leave the closure — never the NSImage itself.
            let size: CGSize? = image.map { CGSize(width: $0.size.width, height: $0.size.height) }

            continuation.yield(
                Delivery(
                    elapsed: start.duration(to: clock.now),
                    hasImage: image != nil,
                    isDegraded: degraded,
                    inCloud: inCloud,
                    cancelled: cancelled,
                    errorText: errorText,
                    pixelSize: size
                )
            )
            // A non-degraded delivery is the last one for this request.
            if !degraded { continuation.finish() }
        }

        // Cancelling the underlying PhotoKit request on termination is what stops
        // an abandoned tile from holding decode capacity it no longer needs.
        continuation.onTermination = { _ in
            PHImageManager.default().cancelImageRequest(requestID)
        }
        return stream
    }

    private func describe(_ s: PHAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: return "notDetermined"
        case .restricted:    return "restricted"
        case .denied:        return "denied"
        case .authorized:    return "authorized"
        case .limited:       return "limited"
        @unknown default:    return "unknown(\(s.rawValue))"
        }
    }
}
