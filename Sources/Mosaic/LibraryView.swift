import AppKit
import MosaicCore
import Photos
import SwiftUI

/// Phase 1's proof that the pipeline works end to end: authorization → fetch →
/// index → thumbnail → pixels on screen, with the counters that say whether it is
/// behaving.
///
/// Deliberately a plain grid. The Moments wall is Phase 3, and putting a
/// half-built wall here would hide exactly the problems this screen exists to
/// surface.
struct LibraryView: View {
    @State private var source = PhotoKitSource()
    @State private var service = ThumbnailService()
    @State private var stats = ThumbnailService.Stats()
    @State private var wallPixelSize = ThumbnailService.defaultWallPixelSize
    @State private var isWallDescriptorReady = false
    @State private var showHUD = true
    @State private var presentation = Presentation.wall

    /// The wall is the front page; the grid stays reachable because it is the
    /// honest view of the library and the one that surfaces problems the wall's
    /// sampling would hide.
    private enum Presentation: String, CaseIterable, Identifiable {
        case wall = "Wall"
        case grid = "Grid"
        var id: Self { self }
    }

    /// How many assets to sample for the bucket probe. Phase 0 found the
    /// threshold to be a sharp policy constant rather than a per-asset property,
    /// so a handful of assets spread across the library settles it.
    private static let probeSampleSize = 8
    /// Roughly the first screenful, pre-fetched so the top of the grid is
    /// populated before it is scrolled to.
    private static let warmCount = 120
    private static let statsInterval = Duration.milliseconds(400)
    private static let tileSide: CGFloat = 120

    var body: some View {
        ZStack(alignment: .topTrailing) {
            content
            if showHUD, source.state == .ready {
                MetricsHUD(source: source, stats: stats, wallPixelSize: wallPixelSize)
                    .padding(12)
            }
        }
        .toolbar {
            Picker("View", selection: $presentation) {
                ForEach(Presentation.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Metrics", isOn: $showHUD)
        }
        .task {
            // PhotoKit's TCC prompt needs a foreground app to attach to.
            NSApp.activate(ignoringOtherApps: true)
            await source.start()
            guard source.state == .ready else { return }

            wallPixelSize = await service.probeWallSize(
                sample: source.index.evenlySpacedSample(Self.probeSampleSize)
            )
            isWallDescriptorReady = true
            await service.warm(assetIDs: source.index.assets.prefix(Self.warmCount).map(\.id))
            await HeadlessRun.reportAndExitIfRequested(source: source, wallPixelSize: wallPixelSize)
        }
        .task {
            while !Task.isCancelled {
                stats = await service.stats
                try? await Task.sleep(for: Self.statsInterval)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch source.state {
        case .idle, .requestingAuthorization:
            message("Asking for access to your Photos library…")
        case .loading:
            message("Reading the library…")
        case .unauthorized(let status):
            unauthorized(status)
        case .ready:
            if isWallDescriptorReady {
                library
            } else {
                message("Reading the library…")
            }
        }
    }

    @ViewBuilder
    private var library: some View {
        Group {
            switch presentation {
            case .wall:
                MomentsWallView(
                    index: source.index,
                    indexRevision: source.reloadCount,
                    service: service
                )
            case .grid: grid
            }
        }
        .safeAreaInset(edge: .top) {
            if source.isLimited { limitedNotice }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: Self.tileSide), spacing: 2)],
                spacing: 2
            ) {
                ForEach(source.index.assets) { asset in
                    ThumbnailTile(asset: asset, service: service)
                        .frame(height: Self.tileSide)
                }
            }
            .padding(2)
        }
    }

    /// Phase 0 confirmed there is no AppKit `presentLimitedLibraryPicker`, so the
    /// only honest thing to offer here is the route to System Settings.
    private var limitedNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Mosaic can only see the photos you selected.")
            Button("Open Privacy Settings") { Self.openPhotosPrivacySettings() }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private func unauthorized(_ status: PHAuthorizationStatus) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
            Text(status == .restricted
                 ? "Access to Photos is restricted by a policy on this Mac."
                 : "Mosaic needs access to your Photos library.")
            Button("Open Privacy Settings") { Self.openPhotosPrivacySettings() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func openPhotosPrivacySettings() {
        guard let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// One tile, shared by the grid and the static wall.
///
/// The `.task(id:)` is doing real work beyond fetching: when the tile scrolls away
/// SwiftUI cancels it, the `AsyncStream` terminates, and the underlying PhotoKit
/// request is cancelled with it. That is the cancellation path the wall depends on,
/// exercised here rather than first tried in Phase 3.
struct ThumbnailTile: View {
    let asset: MediaAsset
    let service: ThumbnailService

    @State private var image: CGImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if asset.kind == .video {
                    Image(systemName: "play.circle.fill")
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .clipped()
            .help(asset.captureVerdict.explanation)
            .task(id: asset.id) {
                // Both deliveries are applied: the degraded one paints instantly,
                // the final one replaces it. Treating the first as final would
                // leave the blurry version on screen forever.
                for await delivery in await service.deliveries(for: asset.id, bucket: .wall) {
                    guard case .image(let thumbnail) = delivery else { continue }
                    image = thumbnail.cgImage
                }
            }
    }
}

/// Lets a Photos-touching run be verified from a terminal.
///
/// Every such run has to go through LaunchServices (`open -n -W -a`), or TCC
/// attributes the request to the terminal and denies it silently — so there has to
/// be a way for the app to report and quit on its own.
enum HeadlessRun {
    @MainActor
    static func reportAndExitIfRequested(source: PhotoKitSource, wallPixelSize: CGFloat) async {
        guard ProcessInfo.processInfo.environment["MOSAIC_EXIT_AFTER_LOAD"] == "1" else { return }

        let log = SpikeLog()
        log.heading("Phase 1 — library load")
        log.info("assets: \(source.index.count)")
        if let duration = source.lastLoadDuration {
            let milliseconds = Double(duration.components.seconds) * 1000
                + Double(duration.components.attoseconds) / 1e15
            log.info(String(format: "core-tier build: %.0f ms", milliseconds))
        }
        log.info("probed wall bucket: \(Int(wallPixelSize))px")

        let videos = source.index.filtered(MediaFilter(kind: .video)).count
        let favorites = source.index.filtered(MediaFilter(favoritesOnly: true)).count
        log.info("videos: \(videos)  favourites: \(favorites)")

        // The capture heuristic decides which tiles the wall shows larger, so what
        // matters is not how many it says yes to but whether it discriminates at
        // all. Broken down by reason, because "has a creation date" is close to
        // universal and would make the classification meaningless on its own.
        var byReason: [CaptureVerdict.Reason: Int] = [:]
        for asset in source.index.assets {
            switch asset.captureVerdict {
            case .captured(let reason), .notCaptured(let reason):
                byReason[reason, default: 0] += 1
            }
        }
        let total = max(source.index.count, 1)
        for (reason, count) in byReason.sorted(by: { $0.value > $1.value }) {
            log.info(String(format: "%5.1f%%  %@ (%d)",
                            Double(count) / Double(total) * 100, reason.rawValue, count))
        }
        reportWallLayout(index: source.index, log: log)
        log.info("resident: \(residentMemoryBytes() / 1024 / 1024) MB")

        if source.index.isEmpty {
            log.fail("index is empty")
        } else {
            log.pass("index built and bucket probed")
        }
        log.finish()
        NSApp.terminate(nil)
    }

    /// Phase 2 evidence against the real library rather than synthetic aspects:
    /// what the bucket mix actually looks like, how long a torus takes to pack,
    /// and whether the derived period covers the viewport.
    private static let reportViewport = CGSize(width: 1440, height: 900)

    @MainActor
    private static func reportWallLayout(index: MediaIndex, log: SpikeLog) {
        let planStart = ContinuousClock.now
        let plan = WallPlan(index: index, viewport: reportViewport)
        let planMilliseconds = milliseconds(since: planStart)

        // Timed apart because the two halves scale differently and Phase 3 has to
        // know which one it is paying for: the deck shuffles the whole library
        // — O(assets) — while the packing only ever touches the ~60 cells that fit
        // the viewport. If the cost is the deck, Phase 3 must build it once and
        // keep it rather than rebuild per resize.
        let deckStart = ContinuousClock.now
        let deck = RotationDeck(assets: index.assets, seed: WallPlan.seed)
        let deckMilliseconds = milliseconds(since: deckStart)

        let mix = deck.bucketWeights
        let total = max(index.count, 1)
        let mixSummary = AspectBucket.allCases.compactMap { bucket -> String? in
            guard let count = mix[bucket] else { return nil }
            return String(format: "%@ %.0f%%", bucket.rawValue, Double(count) / Double(total) * 100)
        }.joined(separator: "  ")

        log.info("bucket mix: \(mixSummary)")
        log.info(String(format: "wall layout: %d rows, %d tiles, period %.0f×%.0f",
                        plan.rowCount, plan.tiles.count,
                        plan.period.width, plan.period.height))
        log.info(String(format: "wall build: %.1f ms total, of which deck shuffle %.1f ms",
                        planMilliseconds, deckMilliseconds))
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1000
            + Double(elapsed.components.attoseconds) / 1e15
    }
}
