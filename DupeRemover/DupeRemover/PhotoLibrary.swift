import Foundation
import Photos
import CryptoKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

nonisolated enum AlbumKind: Hashable, Sendable {
    case smart
    case user
    case shared
}

// A named album the user can optionally scope a scan to. The default scan covers
// the entire library; picking an album just narrows the fetch.
nonisolated struct AlbumOption: Identifiable, Hashable, Sendable {
    let id: String          // PHAssetCollection.localIdentifier
    let title: String
    let count: Int
    let kind: AlbumKind
    let symbolName: String? // SF Symbol for smart albums
    let keyAssetID: String? // cover photo for user/shared album thumbnails

    var isShared: Bool { kind == .shared }
}

/// Where a library photo actually lives, for the row's Info action.
nonisolated struct AssetPlacement: Sendable {
    let source: String
    let albums: [String]
}

/// What a library scan covers. Default is everything; the rest narrow the fetch.
nonisolated enum ScanScope: Hashable, Sendable {
    case entireLibrary
    case personal           // your own photos, including anything synced from a Mac
    case shared             // an iCloud Shared Library or shared albums
    case album(String)      // PHAssetCollection.localIdentifier
}

// The one place the two platforms' image types differ. Everything downstream
// takes a PlatformImage and hands it to SwiftUI's Image(platform:).
#if os(iOS)
typealias PlatformImage = UIImage
#else
typealias PlatformImage = NSImage

extension NSImage {
    /// UIKit's spelling, so callers don't need their own `#if` to reach the bitmap.
    nonisolated var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
#endif

/// A continuation several callers may try to finish at once — the Photos callback,
/// a deadline, the scan being cancelled — where the first one wins and the rest are
/// no-ops. Resuming a checked continuation twice traps, so this cannot be left to
/// "only one of them can really happen".
nonisolated final class ResumeOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?
    private var finished = false

    /// Takes ownership of the continuation. Already finished — Cancel arriving
    /// before the request was even issued — resumes it straight away.
    func hold(_ continuation: CheckedContinuation<Value?, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    /// True if this call is the one that finished it.
    @discardableResult
    func finish(_ value: Value?) -> Bool {
        lock.lock()
        let waiting = continuation
        let first = !finished
        continuation = nil
        finished = true
        lock.unlock()
        waiting?.resume(returning: value)
        return first
    }
}

enum PhotoLibrary {

    // MARK: Authorization

    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    static func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    // MARK: Enumeration

    /// Photos you own. iTunes-synced assets sit here rather than under "shared":
    /// they came off your own Mac, nobody else contributed them.
    nonisolated static let personalSources: PHAssetSourceType = [.typeUserLibrary, .typeiTunesSynced]
    nonisolated static let sharedSources: PHAssetSourceType = [.typeCloudShared]
    nonisolated static let allSources: PHAssetSourceType = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]

    /// Images, newest first, from the named asset sources.
    ///
    /// `includeAssetSourceTypes` matters more than it looks: left unset, a
    /// library-wide `fetchAssets(with:)` returns only `typeUserLibrary` assets. On a
    /// Mac signed into an iCloud Shared Library every asset is `typeCloudShared`
    /// instead, so the fetch came back completely empty — "No photos found." — while
    /// the same photos counted fine through albums, which don't apply that filter.
    nonisolated static func imageFetchOptions(sources: PHAssetSourceType = allSources) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = sources
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return options
    }

    /// How many images each source holds. Both rows only earn their place in the
    /// scope sheet when a library actually mixes the two.
    nonisolated static func sourceCounts() -> (personal: Int, shared: Int) {
        (PHAsset.fetchAssets(with: imageFetchOptions(sources: personalSources)).count,
         PHAsset.fetchAssets(with: imageFetchOptions(sources: sharedSources)).count)
    }

    nonisolated private static func modified(_ asset: PHAsset) -> Double {
        (asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970
    }

    /// All image assets within a scope. Runs off the main actor.
    /// `progress` is called with a 0...1 fraction as enumeration advances — reading
    /// per-asset resources (filename, size) is the slow part for large libraries,
    /// so this drives a real progress bar instead of an indeterminate spinner.
    nonisolated static func fetchImageAssets(
        scope: ScanScope,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) -> [ScanItem] {
        let sources: PHAssetSourceType
        switch scope {
        case .personal: sources = personalSources
        case .shared: sources = sharedSources
        case .entireLibrary, .album: sources = allSources
        }
        let options = imageFetchOptions(sources: sources)

        let result: PHFetchResult<PHAsset>
        if case .album(let albumID) = scope,
           let collection = PHAssetCollection.fetchAssetCollections(
               withLocalIdentifiers: [albumID], options: nil).firstObject {
            result = PHAsset.fetchAssets(in: collection, options: options)
        } else {
            result = PHAsset.fetchAssets(with: options)
        }

        var assets: [ScanItem] = []
        let total = result.count
        assets.reserveCapacity(total)
        let step = max(1, total / 100)   // report at most ~100 progress ticks
        result.enumerateObjects { asset, index, stop in
            // Reading resources for tens of thousands of assets is the longest
            // uninterruptible stretch of a scan unless it checks.
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            let mtime = modified(asset)
            let ctime = asset.creationDate?.timeIntervalSince1970 ?? ScanItem.unknownDate
            let resources = PHAssetResource.assetResources(for: asset)
            let name = resources.first?.originalFilename ?? asset.localIdentifier
            let byteSize = fileSize(of: resources)
            assets.append(ScanItem(
                id: asset.localIdentifier,
                source: .asset(asset.localIdentifier),
                name: name,
                mtime: mtime,
                creationDate: ctime,
                byteSize: byteSize,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                // Pixel count, not byte size: iCloud-only originals often report
                // no local size, and byte-identical photos always share dimensions.
                // Negative once edited: an edit is never identical to its original, and
                // the change drops hashes cached when we still read the original's bytes.
                token: Int64(asset.pixelWidth) * Int64(asset.pixelHeight)
                    * (isEdited(resources.map(\.type)) ? -1 : 1),
                isLocal: isLocallyAvailable(resources),
                hasCompanion: resources.contains { isCompanion($0.type) },
                hasStoredRaw: resources.contains { $0.type == .alternatePhoto }
            ))
            if index % step == 0 || index == total - 1 {
                progress(total > 0 ? Double(index + 1) / Double(total) : 1)
            }
        }
        return assets
    }

    /// Sidebar order and SF Symbol for PhotoKit smart albums.
    nonisolated static func smartAlbumMetadata(
        for subtype: PHAssetCollectionSubtype
    ) -> (order: Int, symbol: String) {
        switch subtype {
        case .smartAlbumUserLibrary:    return (0,  "clock")
        case .smartAlbumFavorites:      return (1,  "heart")
        case .smartAlbumRecentlyAdded:  return (2,  "clock.arrow.circlepath")
        case .smartAlbumSelfPortraits:  return (3,  "person.crop.square")
        case .smartAlbumLivePhotos:     return (4,  "livephoto")
        case .smartAlbumDepthEffect:    return (5,  "f.cursive.circle")
        case .smartAlbumPanoramas:      return (6,  "pano")
        case .smartAlbumScreenshots:    return (7,  "camera.viewfinder")
        case .smartAlbumBursts:         return (8,  "square.stack.3d.down.right")
        case .smartAlbumRAW:            return (9,  "camera.aperture")
        case .smartAlbumAnimated:       return (10, "square.stack")
        case .smartAlbumLongExposures:  return (11, "rays")
        case .smartAlbumUnableToUpload: return (12, "icloud.slash")
        default:                        return (99, "photo.on.rectangle")
        }
    }

    /// User-visible albums (smart albums, user albums, shared albums) with non-zero counts.
    nonisolated static func fetchAlbums() -> [AlbumOption] {
        var smart: [(order: Int, option: AlbumOption)] = []
        var user: [AlbumOption] = []
        var shared: [AlbumOption] = []

        func collect(
            _ result: PHFetchResult<PHAssetCollection>,
            isSmart: Bool
        ) {
            result.enumerateObjects { collection, _, _ in
                let opts = PHFetchOptions()
                opts.includeAssetSourceTypes = allSources
                opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
                let fetched = PHAsset.fetchAssets(in: collection, options: opts)
                let count = fetched.count
                guard count > 0, let title = collection.localizedTitle else { return }

                if isSmart {
                    let meta = smartAlbumMetadata(for: collection.assetCollectionSubtype)
                    smart.append((
                        order: meta.order,
                        option: AlbumOption(
                            id: collection.localIdentifier,
                            title: title,
                            count: count,
                            kind: .smart,
                            symbolName: meta.symbol,
                            keyAssetID: nil
                        )
                    ))
                } else {
                    let kind: AlbumKind = collection.assetCollectionSubtype == .albumCloudShared
                        ? .shared : .user
                    let keyAssetID = PHAsset.fetchKeyAssets(in: collection, options: opts)?
                        .firstObject?.localIdentifier
                        ?? fetched.lastObject?.localIdentifier
                    let option = AlbumOption(
                        id: collection.localIdentifier,
                        title: title,
                        count: count,
                        kind: kind,
                        symbolName: nil,
                        keyAssetID: keyAssetID
                    )
                    if kind == .shared {
                        shared.append(option)
                    } else {
                        user.append(option)
                    }
                }
            }
        }

        collect(PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum, subtype: .any, options: nil), isSmart: true)
        collect(PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: nil), isSmart: false)

        let byCountThenTitle: (AlbumOption, AlbumOption) -> Bool = {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }

        let sortedSmart = smart.sorted {
            if $0.order != $1.order { return $0.order < $1.order }
            return byCountThenTitle($0.option, $1.option)
        }.map(\.option)

        return sortedSmart
            + user.sorted(by: byCountThenTitle)
            + shared.sorted(by: byCountThenTitle)
    }

    /// Where one photo lives: the library it came from and the albums holding it.
    /// Looked up for a single asset on demand, which is the only reason the
    /// per-asset album fetch is affordable at all.
    nonisolated static func placement(forAssetID id: String) -> AssetPlacement? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        else { return nil }

        // User albums only. Smart albums would add "Recents" to every single photo.
        // Shared albums come back in the same fetch under the cloud-shared subtype,
        // which is the only thing that names where a shared photo came from.
        var albums: [String] = []
        var sharedAlbums: [String] = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
            .enumerateObjects { collection, _, _ in
                guard let title = collection.localizedTitle else { return }
                if collection.assetCollectionSubtype == .albumCloudShared {
                    sharedAlbums.append(title)
                } else {
                    albums.append(title)
                }
            }

        let source: String
        if asset.sourceType.contains(.typeCloudShared) {
            // No public API names the iCloud Shared Photo Library itself, so a photo
            // that isn't in a shared album can only be reported generically.
            // ponytail: first album wins when a photo is in several; list them all if it comes up.
            source = sharedAlbums.first.map { "Shared album “\($0)”" } ?? "iCloud Shared Library"
        } else if asset.sourceType.contains(.typeiTunesSynced) {
            source = "Synced from a computer"
        } else {
            source = "Personal library"
        }
        return AssetPlacement(source: source, albums: (albums + sharedAlbums).sorted())
    }

    // MARK: Hashing (identical detection)

    /// SHA-256 of the primary image resource, streamed in chunks so large originals
    /// never sit fully in memory. Local-only: iCloud-only originals are skipped to
    /// keep the "everything stays on device" guarantee. Returns nil if unavailable.
    ///
    /// The request has three ways to end — its own completion handler, Cancel, or a
    /// deadline — because with network access off it sometimes has none of its own.
    /// Some cloud-shared assets never call back at all: `locallyAvailable` reads true
    /// off a local rendition while the original still lives in the cloud, and the
    /// request then sits there rather than erroring. One such photo in the entire
    /// shared library parked a hash worker for the rest of the scan, and a bare
    /// continuation gave Cancel nothing to interrupt.
    nonisolated static func sha256(forAssetID id: String) async -> String? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              let resource = primaryImageResource(for: asset) else { return nil }

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false

        var hasher = SHA256()
        let gate = ResumeOnce<String>()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Held before the request is issued, so the completion handler can
                // never fire against an empty gate and lose a good digest.
                gate.hold(continuation)
                let requestID = PHAssetResourceManager.default()
                    .requestData(for: resource, options: options) { chunk in
                        hasher.update(data: chunk)
                    } completionHandler: { error in
                        gate.finish(error == nil
                            ? hasher.finalize().map { String(format: "%02x", $0) }.joined()
                            : nil)
                    }
                // ponytail: fixed ceiling. Network access is off, so every byte read
                // here is local — a request that has said nothing for 30s is stuck,
                // not slow. Make it adaptive only if a real photo ever trips it.
                DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
                    PHAssetResourceManager.default().cancelDataRequest(requestID)
                    if gate.finish(nil) {
                        // Prints the culprit: this is the only place a photo goes
                        // unread without Photos ever saying why.
                        print("DupeRemover: hash request timed out for asset \(id)")
                    }
                }
            }
        } onCancel: {
            // The orphaned request is cancelled by the deadline above; the scan
            // stops waiting on it now.
            gate.finish(nil)
        }
    }

    nonisolated private static func primaryImageResource(for asset: PHAsset) -> PHAssetResource? {
        primaryImageResource(in: PHAssetResource.assetResources(for: asset))
    }

    nonisolated private static func primaryImageResource(in resources: [PHAssetResource]) -> PHAssetResource? {
        primaryIndex(of: resources.map(\.type)).map { resources[$0] }
    }

    /// The photo as it looks now. An edited one keeps its original as `.photo` beside the
    /// edited `.fullSizePhoto`; reading the original would call an edit and its unedited
    /// copy identical. Nil when there's an edit whose result we can't read.
    nonisolated static func primaryIndex(of types: [PHAssetResourceType]) -> Int? {
        if let edited = types.firstIndex(of: .fullSizePhoto) { return edited }
        if isEdited(types) { return nil }
        return types.firstIndex(of: .photo) ?? types.indices.first
    }

    nonisolated static func isEdited(_ types: [PHAssetResourceType]) -> Bool {
        types.contains(.fullSizePhoto) || types.contains(.adjustmentData)
    }

    /// On-disk byte size of an asset's primary image resource. `fileSize` isn't part
    /// of the public `PHAssetResource` API, so we read it via KVC; returns 0 when the
    /// key is missing (e.g. iCloud-only originals that report no local size).
    nonisolated private static func fileSize(of resources: [PHAssetResource]) -> Int64 {
        guard let primary = primaryImageResource(in: resources) else { return 0 }
        return totalSize(([primary] + resources.filter { isCompanion($0.type) })
            .map { $0.value(forKey: "fileSize") as? Int64 })
    }

    /// A Live Photo's video or a RAW stored with the photo: deleted along with it, so it
    /// counts toward the size, or "Keep largest file" would give up a RAW original.
    nonisolated static func isCompanion(_ type: PHAssetResourceType) -> Bool {
        type == .pairedVideo || type == .alternatePhoto
    }

    /// 0, meaning unknown, unless every part's size is known.
    nonisolated static func totalSize(_ sizes: [Int64?]) -> Int64 {
        sizes.allSatisfy { ($0 ?? 0) > 0 } ? sizes.reduce(0) { $0 + ($1 ?? 0) } : 0
    }

    /// Whether the original bytes are on this device. Also not public API — same KVC
    /// route as `fileSize`. A missing key reads as available, so the worst an OS
    /// change can do is put us back to today's behaviour of finding out by failing.
    nonisolated private static func isLocallyAvailable(_ resources: [PHAssetResource]) -> Bool {
        (primaryImageResource(in: resources)?.value(forKey: "locallyAvailable") as? Bool) ?? true
    }

    // MARK: Image requests (similarity + thumbnails)

    /// A downscaled CGImage suitable for Vision feature-print generation.
    ///
    /// Opportunistic, not `.highQualityFormat`: with network access off, asking for full
    /// quality returns nil for an iCloud-only asset rather than falling back to the
    /// downscaled rendition Photos already keeps on device. Vision only ever wanted
    /// `maxPixel`, so that rendition is a perfectly good input — and it's the only way
    /// an optimised library gets fingerprinted at all.
    ///
    /// When `allowNetwork` is true, transient iCloud / Shared Stream download errors
    /// (e.g. CloudPhotoLibraryErrorDomain Code=81 under throttling or spotty Wi-Fi)
    /// are retried briefly with backoff before giving up on the asset.
    nonisolated static func cgImage(
        forAssetID id: String,
        maxPixel: CGFloat,
        allowNetwork: Bool = false
    ) async -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        else { return nil }

        let retryDelays: [Duration] = allowNetwork ? [.milliseconds(1500), .milliseconds(3500)] : []
        for attempt in 0...retryDelays.count {
            if Task.isCancelled { return nil }
            let outcome = await requestPlatformImage(
                for: asset,
                targetSize: CGSize(width: maxPixel, height: maxPixel),
                contentMode: .aspectFit,
                allowNetwork: allowNetwork,
                deliveryMode: .opportunistic,
                timeout: allowNetwork ? 60 : 30
            )
            // A print computed from a 100px placeholder isn't comparable with prints from
            // sharp images, and the cache key is (id, mtime, token) — downloading the
            // original later won't invalidate it, so a bad print would stick forever.
            // ponytail: crude size floor; tag prints with their source resolution if
            // distances turn out noisy.
            if let cg = outcome.image?.cgImage,
               CGFloat(max(cg.width, cg.height)) >= maxPixel / 2 {
                return cg
            }
            guard outcome.retryableError, attempt < retryDelays.count else { return nil }
            do {
                try await Task.sleep(for: retryDelays[attempt])
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Progressively delivers images for the long-press preview: Photos yields a
    /// fast, low-resolution version first (usually from cache, near-instant) and
    /// then the full-quality image once it's ready. Consuming each yield in turn
    /// means the user sees a blurry placeholder immediately instead of a spinner —
    /// or, worse, the previously shown photo — while the real one loads. Allows
    /// iCloud so the full photo can be shown even if the original isn't local.
    nonisolated static func previewImages(forAssetID id: String, maxPixel: CGFloat) -> AsyncStream<(image: PlatformImage, isFinal: Bool)> {
        AsyncStream { continuation in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
            else { continuation.finish(); return }

            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .opportunistic   // degraded delivery first, then full
            // Not .fast: that may deliver a 48 MP original whole, and Compare shows several
            // at once. Never more than the photo has, or .exact would enlarge it.
            options.resizeMode = .exact
            let side = min(maxPixel, CGFloat(max(asset.pixelWidth, asset.pixelHeight)))

            let manager = PHImageManager.default()
            let requestID = manager.requestImage(
                for: asset,
                targetSize: CGSize(width: side, height: side),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                // Opportunistic mode calls back at least twice (degraded → full).
                // Finish once the final image arrives, or on cancel/error.
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let failed = info?[PHImageErrorKey] != nil
                if let image { continuation.yield((image, !degraded && !cancelled && !failed)) }
                if !degraded || cancelled || failed {
                    continuation.finish()
                }
            }

            continuation.onTermination = { _ in
                manager.cancelImageRequest(requestID)
            }
        }
    }

    /// A square thumbnail for the results list. Allows iCloud so previews still show.
    nonisolated static func thumbnail(forAssetID id: String, pointSize: CGFloat, scale: CGFloat) async -> PlatformImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        else { return nil }
        let px = pointSize * scale
        return await requestPlatformImage(
            for: asset,
            targetSize: CGSize(width: px, height: px),
            contentMode: .aspectFill,
            allowNetwork: true,
            deliveryMode: .opportunistic,
            timeout: 60
        ).image
    }

    /// Thread-safe state shared between the Photos callback, the timeout timer,
    /// and task cancellation in `requestPlatformImage`.
    nonisolated private final class ImageRequestState: @unchecked Sendable {
        private let lock = NSLock()
        private var lastImage: PlatformImage?
        private var requestID: PHImageRequestID?
        private var cancelled = false

        func record(_ image: PlatformImage?) -> PlatformImage? {
            lock.lock(); defer { lock.unlock() }
            if let image { lastImage = image }
            return image ?? lastImage
        }

        var latestImage: PlatformImage? {
            lock.lock(); defer { lock.unlock() }
            return lastImage
        }

        /// Stores the issued request ID, or cancels it immediately if Cancel already arrived.
        func setRequestID(_ id: PHImageRequestID, manager: PHImageManager) {
            lock.lock()
            let alreadyCancelled = cancelled
            if !alreadyCancelled { requestID = id }
            lock.unlock()
            if alreadyCancelled { manager.cancelImageRequest(id) }
        }

        func cancel(manager: PHImageManager) {
            lock.lock()
            cancelled = true
            let id = requestID
            requestID = nil
            lock.unlock()
            if let id { manager.cancelImageRequest(id) }
        }
    }

    nonisolated private struct ImageFetchOutcome: @unchecked Sendable {
        let image: PlatformImage?
        let retryableError: Bool
    }

    nonisolated private static func requestPlatformImage(
        for asset: PHAsset,
        targetSize: CGSize,
        contentMode: PHImageContentMode,
        allowNetwork: Bool,
        deliveryMode: PHImageRequestOptionsDeliveryMode,
        timeout: TimeInterval
    ) async -> ImageFetchOutcome {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.deliveryMode = deliveryMode
        options.resizeMode = .fast
        // We only want a single, final delivery for our async/await call site.
        options.isSynchronous = false

        let manager = PHImageManager.default()
        let gate = ResumeOnce<ImageFetchOutcome>()
        let state = ImageRequestState()
        let assetID = asset.localIdentifier

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.hold(continuation)
                let requestID = manager.requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: contentMode,
                    options: options
                ) { image, info in
                    // Opportunistic mode can call back twice (degraded then full); only
                    // resume once, on the final delivery. When the full-quality version
                    // would need a download we've disallowed, that final callback carries
                    // no image — so hand back the best rendition we were actually given
                    // rather than nothing.
                    let best = state.record(image)
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    let failed = info?[PHImageErrorKey] != nil
                    guard !degraded || cancelled || failed else { return }
                    gate.finish(ImageFetchOutcome(
                        image: best,
                        retryableError: allowNetwork && failed && !cancelled
                    ))
                }
                state.setRequestID(requestID, manager: manager)

                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    state.cancel(manager: manager)
                    if gate.finish(ImageFetchOutcome(image: state.latestImage, retryableError: false)) {
                        print("DupeRemover: image request timed out for asset \(assetID)")
                    }
                }
            }
        } onCancel: {
            state.cancel(manager: manager)
            gate.finish(nil)
        }
        return result ?? ImageFetchOutcome(image: nil, retryableError: false)
    }

    // MARK: Deletion

    /// Moves the given assets to "Recently Deleted". iOS shows its own confirmation
    /// sheet; the user can restore from Recently Deleted for ~30 days.
    /// Which of these are still in the library.
    static func modificationTimes(ids: [String]) -> [String: Double] {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = allSources
        options.includeHiddenAssets = true
        var found: [String: Double] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
            .enumerateObjects { asset, _, _ in found[asset.localIdentifier] = modified(asset) }
        return found
    }

    static func deleteAssets(ids: [String]) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}
