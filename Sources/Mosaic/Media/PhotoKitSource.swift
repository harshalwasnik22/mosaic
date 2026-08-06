import Foundation
import MosaicCore
import Photos

extension MediaKind {
    init(_ mediaType: PHAssetMediaType) {
        switch mediaType {
        case .image: self = .image
        case .video: self = .video
        default:     self = .other
        }
    }
}

extension MediaAsset {
    /// Reads only the properties `PHAsset` already has in memory. Nothing here
    /// triggers a decode, a resource fetch or an iCloud download — which is what
    /// makes it safe to do for every asset in the library at launch.
    init(_ asset: PHAsset) {
        self.init(
            id: asset.localIdentifier,
            kind: MediaKind(asset.mediaType),
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            creationDate: asset.creationDate,
            isFavorite: asset.isFavorite,
            // `sourceType` is an option set, not a single value.
            isUserLibrary: asset.sourceType.contains(.typeUserLibrary),
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            hasLocation: asset.location != nil
        )
    }
}

/// Owns authorization, the library fetch, and keeping the index live.
///
/// `@MainActor` because it is the facade the UI observes. Change notifications
/// arrive on an arbitrary queue and hop here before touching any state.
@MainActor
@Observable
final class PhotoKitSource {
    enum State: Equatable {
        case idle
        case requestingAuthorization
        /// Terminal for this launch — the user has to change it in System Settings.
        case unauthorized(PHAuthorizationStatus)
        case loading
        case ready
    }

    private(set) var state: State = .idle
    private(set) var index = MediaIndex()
    /// Phase 0 confirmed there is no AppKit `presentLimitedLibraryPicker`, so when
    /// this is true the UI must point at System Settings rather than offer an
    /// in-app way to revise the selection.
    private(set) var isLimited = false
    private(set) var lastLoadDuration: Duration?
    private(set) var reloadCount = 0

    /// Photos posts a change for every library mutation, and an iCloud sync can
    /// post a burst of them. Coalescing them keeps one rebuild per burst.
    private static let reloadDebounce = Duration.milliseconds(300)

    private var observer: ChangeObserver?
    private var reloadTask: Task<Void, Never>?

    func start() async {
        guard state == .idle else { return }
        state = .requestingAuthorization

        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            state = .unauthorized(status)
            return
        }
        isLimited = status == .limited

        await load()

        // Registered only after the first load, so the observer can never fire
        // against an empty index.
        //
        // Never unregistered: there is exactly one source for the lifetime of the
        // app, and `PHPhotoLibrary` outlives it either way.
        let observer = ChangeObserver { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        PHPhotoLibrary.shared().register(observer)
        self.observer = observer
    }

    private func load() async {
        state = .loading
        let clock = ContinuousClock()
        let start = clock.now
        let assets = await Task.detached(priority: .userInitiated) {
            Self.fetchCoreTier()
        }.value
        lastLoadDuration = start.duration(to: clock.now)
        index = MediaIndex(assets)
        state = .ready
    }

    // ponytail: a library change rebuilds the whole core tier rather than applying
    // `PHFetchResultChangeDetails` deltas. Changes arrive seconds apart, not per
    // frame, and one debounced pass over free properties is cheaper to get right
    // than incremental insert/delete/move bookkeeping. Switch to deltas if that
    // pass ever shows up in the frame budget at 100k assets.
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.reloadDebounce)
            guard !Task.isCancelled, let self else { return }
            self.reloadCount += 1
            await self.load()
        }
    }

    /// Reads every asset's core-tier properties.
    ///
    /// `nonisolated static` so it can run off the main actor: this is O(library)
    /// and must never sit on the path that draws a frame. It returns plain
    /// `Sendable` values, so no PhotoKit object crosses back.
    nonisolated private static func fetchCoreTier() -> [MediaAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)

        var assets: [MediaAsset] = []
        assets.reserveCapacity(result.count)
        for position in 0..<result.count {
            assets.append(MediaAsset(result.object(at: position)))
        }
        return assets
    }
}

/// Forwards PhotoKit change notifications, which arrive on an arbitrary queue.
///
/// Separate from `PhotoKitSource` precisely because of that: the source is
/// `@MainActor`, and this has to be callable from anywhere. It holds nothing but
/// a `@Sendable` closure that hops.
private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange()
    }
}
