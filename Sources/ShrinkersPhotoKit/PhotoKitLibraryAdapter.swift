import Foundation
import Photos
import ShrinkersCore

/// The only code in the app that talks to PhotoKit.
///
/// Implements Core's read-only seams: `loadAll()` enumerates every asset
/// (hidden included) and reports sizes PhotoKit already knows. Nothing is
/// downloaded, requested, or written — a scan is read-only by construction.
///
/// Resource facts (total byte size, original UTI) are expensive: one
/// `PHAssetResource.assetResources` round trip per asset costs ~1.7 ms on the
/// reference library. `loadAll(reusing:)` only reads them when the cached
/// snapshot's modification date, edit flag, media type and Live Photo flag no
/// longer match, so a library edit only reprocesses the changed items.
public final class PhotoKitLibraryAdapter: LibraryLoader, LibraryAccess,
                                           LibraryChangeTokens, CachedLibraryLoader,
                                           ProgressiveLibraryLoader, @unchecked Sendable {
    public init() {}

    public func currentStatus() async -> LibraryAccessStatus {
        Self.status(for: PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestAccess() async -> LibraryAccessStatus {
        Self.status(for: await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    // MARK: - LibraryChangeTokens

    public func captureToken() -> String? {
        LibraryChangeGate.captureToken()
    }

    public func isUnchanged(since token: String?) -> Bool {
        LibraryChangeGate.isUnchanged(since: token)
    }

    // MARK: - LibraryLoader

    public func loadAll() async throws -> [AssetSnapshot] {
        try await loadAll(reusing: [])
    }

    public func loadAll(reusing cached: [AssetSnapshot]) async throws -> [AssetSnapshot] {
        try await loadAll(reusing: cached, progress: { _ in })
    }

    public func loadAll(
        reusing cached: [AssetSnapshot],
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> [AssetSnapshot] {
        var cachedByID: [String: AssetSnapshot] = [:]
        cachedByID.reserveCapacity(cached.count)
        for snapshot in cached {
            cachedByID[snapshot.localIdentifier] = snapshot
        }

        // Fetching basic PHAsset fields is cheap (~0.2 s for 11k); the
        // per-asset resource round trip is the expensive part.
        let fetch = PHAsset.fetchAssets(with: Self.fetchOptions())
        var assetList: [PHAsset] = []
        assetList.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in assetList.append(asset) }

        // Unedited assets only: read their footprint from Photos.sqlite in one
        // pass instead of paying a PhotoKit resource round trip per asset.
        var databaseCandidates: [String] = []
        databaseCandidates.reserveCapacity(assetList.count)
        for asset in assetList {
            if let old = cachedByID[asset.localIdentifier], Self.canReuseResourceFacts(from: old, for: asset) {
                continue
            }
            if asset.hasAdjustments { continue }
            databaseCandidates.append(asset.localIdentifier)
        }
        let databaseFacts = PhotosDatabaseFactsReader.facts(forIdentifiers: databaseCandidates)

        var snapshots = [AssetSnapshot](repeating: AssetSnapshot(localIdentifier: ""), count: assetList.count)
        var needsResources: [(index: Int, asset: PHAsset)] = []
        var reused = 0
        var fromDatabase = 0
        for (index, asset) in assetList.enumerated() {
            if let old = cachedByID[asset.localIdentifier], Self.canReuseResourceFacts(from: old, for: asset) {
                snapshots[index] = Self.snapshot(for: asset, resourceFacts: ResourceFacts(
                    byteSize: old.byteSize, uniformTypeIdentifier: old.uniformTypeIdentifier
                ))
                reused += 1
            } else if !asset.hasAdjustments,
                      let facts = databaseFacts[PhotosDatabaseFactsReader.bareUUID(asset.localIdentifier)] {
                snapshots[index] = Self.snapshot(for: asset, resourceFacts: ResourceFacts(
                    byteSize: facts.byteSize, uniformTypeIdentifier: facts.uniformTypeIdentifier
                ))
                fromDatabase += 1
            } else {
                snapshots[index] = Self.snapshot(for: asset, resourceFacts: ResourceFacts(
                    byteSize: nil, uniformTypeIdentifier: nil
                ))
                needsResources.append((index, asset))
            }
        }

        let reusedOrLocal = reused + fromDatabase
        if !needsResources.isEmpty {
            let activity: ScanActivity = cached.isEmpty ? .measuring : .updating
            progress(ScanProgress(
                activity: activity, completed: 0, total: needsResources.count,
                reusedCount: reusedOrLocal, estimatedRemaining: nil
            ))
            var estimator = ScanETAEstimator()
            estimator.start()
            var lastEmit = CFAbsoluteTimeGetCurrent()
            for (offset, entry) in needsResources.enumerated() {
                let facts = Self.readResourceFacts(for: entry.asset)
                snapshots[entry.index] = Self.snapshot(for: entry.asset, resourceFacts: facts)
                let completed = offset + 1
                let now = CFAbsoluteTimeGetCurrent()
                if completed == needsResources.count || now - lastEmit >= 0.1 {
                    let eta = estimator.update(completed: completed, total: needsResources.count)
                    progress(ScanProgress(
                        activity: activity, completed: completed, total: needsResources.count,
                        reusedCount: reusedOrLocal, estimatedRemaining: eta
                    ))
                    lastEmit = now
                }
            }
        }
        progress(ScanProgress(
            activity: .finishing, completed: assetList.count, total: assetList.count,
            reusedCount: reusedOrLocal, estimatedRemaining: 0
        ))
        return snapshots
    }

    // MARK: - Snapshot mapping

    private struct ResourceFacts {
        let byteSize: Int64?
        let uniformTypeIdentifier: String?
    }

    private static func status(for status: PHAuthorizationStatus) -> LibraryAccessStatus {
        switch status {
        case .authorized, .limited: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeHiddenAssets = true
        return options
    }

    private static func snapshot(for asset: PHAsset, resourceFacts: ResourceFacts) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: asset.localIdentifier,
            creationDate: asset.creationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            isVideo: asset.mediaType == .video,
            duration: asset.duration,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
            isFavorite: asset.isFavorite,
            hasAdjustments: asset.hasAdjustments,
            isHidden: asset.isHidden,
            byteSize: resourceFacts.byteSize,
            modificationDate: asset.modificationDate,
            uniformTypeIdentifier: resourceFacts.uniformTypeIdentifier
        )
    }

    private static func canReuseResourceFacts(from cached: AssetSnapshot, for asset: PHAsset) -> Bool {
        // A missing modification date cannot prove the resources are unchanged.
        guard let modified = asset.modificationDate else { return false }
        return sameModificationDate(cached.modificationDate, modified)
            && cached.hasAdjustments == asset.hasAdjustments
            && cached.isVideo == (asset.mediaType == .video)
            && cached.isLivePhoto == asset.mediaSubtypes.contains(.photoLive)
            && cached.pixelWidth == asset.pixelWidth
            && cached.pixelHeight == asset.pixelHeight
    }

    /// JSON stores dates as seconds since 1970; converting back through
    /// `Date` can differ from PhotoKit's value by ~1e-7 s, so exact
    /// comparison would call unchanged edited assets changed on every scan.
    static func sameModificationDate(_ cached: Date?, _ current: Date?) -> Bool {
        guard let cached, let current else { return false }
        return abs(cached.timeIntervalSinceReferenceDate - current.timeIntervalSinceReferenceDate) < 0.001
    }

    /// One `PHAssetResource.assetResources` call yields both facts: the total
    /// footprint across every resource (edited render, Live Photo motion,
    /// metadata sidecars) and the original resource's type.
    private static func readResourceFacts(for asset: PHAsset) -> ResourceFacts {
        let resources = PHAssetResource.assetResources(for: asset)
        let total = resources.reduce(Int64(0)) { sum, resource in
            let size = resource.value(forKey: "fileSize") as? Int64 ?? 0
            return sum + max(0, size)
        }
        let preferred: [PHAssetResourceType] = asset.mediaType == .video
            ? [.video, .fullSizeVideo]
            : [.photo, .fullSizePhoto]
        var uniformTypeIdentifier: String?
        for type in preferred {
            if let resource = resources.first(where: { $0.type == type }) {
                uniformTypeIdentifier = resource.uniformTypeIdentifier
                break
            }
        }
        if uniformTypeIdentifier == nil {
            uniformTypeIdentifier = resources.first?.uniformTypeIdentifier
        }
        return ResourceFacts(
            byteSize: total > 0 ? total : nil,
            uniformTypeIdentifier: uniformTypeIdentifier
        )
    }
}
