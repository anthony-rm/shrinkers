import CoreLocation
import Foundation
import Photos
import ShrinkersCore
import UniformTypeIdentifiers

/// PhotoKit side of the replacement pipeline: reads and restores metadata,
/// creates the copy as a new asset, confirms it, re-checks the original and
/// deletes originals only through PhotoKit's change request (Recently
/// Deleted, 30-day recovery).
///
/// Title, caption and keywords go through Photos automation because PhotoKit
/// has no API for them; albums, favorite, hidden, date and location go
/// through PhotoKit. Every field is verified on the copy before the original
/// is touched.
public final class PhotoKitReplacementService: ItemMetadataProviding, PhotosReplacing, @unchecked Sendable {
    private let scripting: any PhotosScripting
    private let cloudConfirmationTimeout: TimeInterval
    private let cloudPollIntervalNanoseconds: UInt64
    private let syncedLookupAvailable: Bool
    private let nativeMetadataAvailable: Bool

    public init(
        scripting: any PhotosScripting = PhotosAppleScriptBridge(),
        cloudConfirmationTimeout: TimeInterval = 120,
        cloudPollIntervalNanoseconds: UInt64 = 1_000_000_000,
        nativeMetadataAvailable: Bool = PhotoKitReplacementService.systemNativeMetadataAvailable
    ) {
        self.scripting = scripting
        self.cloudConfirmationTimeout = cloudConfirmationTimeout
        self.cloudPollIntervalNanoseconds = cloudPollIntervalNanoseconds
        self.syncedLookupAvailable = PHPhotoLibrary.shared().responds(
            to: NSSelectorFromString("localIdentifierMappingsForSyncedCloudIdentifiers:")
        )
        self.nativeMetadataAvailable = nativeMetadataAvailable && Self.hasNativeMetadataAPI
    }

    /// PhotoKit exposes caption and keywords natively on macOS 27+; on older
    /// systems (or a build with an older SDK) Photos automation still carries
    /// them.
    public static var systemNativeMetadataAvailable: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private static var hasNativeMetadataAPI: Bool {
        if #available(macOS 27.0, *) { return true }
        return false
    }

    // MARK: - ItemMetadataProviding

    public func metadata(for asset: AssetSnapshot) async throws -> ItemMetadata {
        guard let phAsset = Self.fetchAsset(asset.localIdentifier) else {
            throw ReplacementError.metadataUnreadable(localized("The original is no longer in Photos."))
        }
        let scriptMetadata: PhotosScriptMetadata
        do {
            scriptMetadata = try await readScriptMetadata(identifier: asset.localIdentifier, phAsset: phAsset)
        } catch {
            throw ReplacementError.metadataUnreadable(Self.describe(error))
        }
        let albums = Self.userAlbums(containing: phAsset).map {
            AlbumMembership(id: $0.localIdentifier, title: $0.localizedTitle ?? "")
        }
        return ItemMetadata(
            creationDate: phAsset.creationDate,
            location: phAsset.location.map {
                PhotoLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
            },
            isFavorite: phAsset.isFavorite,
            isHidden: phAsset.isHidden,
            hasAdjustments: phAsset.hasAdjustments,
            modificationDate: phAsset.modificationDate,
            albums: albums,
            title: scriptMetadata.title,
            caption: scriptMetadata.caption,
            keywords: scriptMetadata.keywords
        )
    }

    // MARK: - PhotosReplacing

    public func createCopy(_ context: ReplacementContext) async throws -> String {
        var collections: [PHAssetCollection] = []
        let albumIDs = context.metadata.albums.map(\.id)
        if !albumIDs.isEmpty {
            let fetch = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: albumIDs, options: nil
            )
            fetch.enumerateObjects { collection, _, _ in collections.append(collection) }
            guard collections.count == albumIDs.count else {
                throw ReplacementError.copyRejected(localized("An album the original belongs to is no longer available."))
            }
        }

        if context.kind == .livePhoto && context.copyPairedVideoURL == nil {
            throw ReplacementError.copyRejected(localized("The Live Photo's motion clip wasn't staged."))
        }
        var createdIdentifier: String?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let shortID = UUID().uuidString.prefix(8)
                if context.kind == .livePhoto, let motionURL = context.copyPairedVideoURL {
                    let stillOptions = PHAssetResourceCreationOptions()
                    Self.setType(context.copyTypeIdentifier, on: stillOptions)
                    stillOptions.originalFilename = "Shrinkers-\(shortID).\(context.copyURL.pathExtension)"
                    request.addResource(with: .photo, fileURL: context.copyURL, options: stillOptions)
                    let motionOptions = PHAssetResourceCreationOptions()
                    Self.setType(
                        context.copyPairedVideoTypeIdentifier ?? "com.apple.quicktime-movie",
                        on: motionOptions
                    )
                    motionOptions.originalFilename = "Shrinkers-\(shortID)-motion.\(motionURL.pathExtension)"
                    request.addResource(with: .pairedVideo, fileURL: motionURL, options: motionOptions)
                } else {
                    let resourceType: PHAssetResourceType = context.kind == .video ? .video : .photo
                    let options = PHAssetResourceCreationOptions()
                    Self.setType(context.copyTypeIdentifier, on: options)
                    options.originalFilename = "Shrinkers-\(shortID).\(context.copyURL.pathExtension)"
                    request.addResource(with: resourceType, fileURL: context.copyURL, options: options)
                }
                request.creationDate = context.metadata.creationDate
                if let location = context.metadata.location {
                    request.location = CLLocation(latitude: location.latitude, longitude: location.longitude)
                }
                request.isFavorite = context.metadata.isFavorite
                request.isHidden = context.metadata.isHidden
                self.applyNativeMetadata(context.metadata, to: request)
                guard let placeholder = request.placeholderForCreatedAsset else { return }
                for album in collections {
                    PHAssetCollectionChangeRequest(for: album)?
                        .addAssets([placeholder] as NSFastEnumeration)
                }
                createdIdentifier = placeholder.localIdentifier
            }
        } catch {
            if let createdIdentifier {
                await discardCopy(identifier: createdIdentifier)
            }
            throw ReplacementError.copyRejected(error.localizedDescription)
        }

        guard let newIdentifier = createdIdentifier else {
            throw ReplacementError.copyRejected(localized("Photos didn't return the new item."))
        }

        let scriptMetadata = PhotosScriptMetadata(
            title: context.metadata.title,
            caption: context.metadata.caption,
            keywords: context.metadata.keywords
        )
        // On macOS 27+ the native request already carried caption and
        // keywords; Photos automation is only needed for a title, and its
        // script writes every field at once, so keep the full triple there.
        let needsScripting: Bool
        if nativeMetadataAvailable {
            needsScripting = !scriptMetadata.title.isEmpty
        } else {
            needsScripting = !scriptMetadata.isEmpty
        }
        if needsScripting {
            do {
                try await scripting.applyMetadata(scriptMetadata, to: newIdentifier)
            } catch {
                await discardCopy(identifier: newIdentifier)
                throw ReplacementError.copyRejected(
                    localized("The copy's title, caption or keywords couldn't be restored. %@", Self.describe(error))
                )
            }
        }
        return newIdentifier
    }

    public func verifyCopy(identifier: String, matches metadata: ItemMetadata) async throws -> [MetadataIssue] {
        guard let phAsset = Self.fetchAsset(identifier) else {
            return [.copyMissing]
        }
        let scriptMetadata: PhotosScriptMetadata
        do {
            scriptMetadata = try await readScriptMetadata(
                identifier: identifier, phAsset: phAsset, expected: metadata
            )
        } catch {
            throw ReplacementError.metadataUnreadable(Self.describe(error))
        }
        let actual = ItemMetadata(
            creationDate: phAsset.creationDate,
            location: phAsset.location.map {
                PhotoLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
            },
            isFavorite: phAsset.isFavorite,
            isHidden: phAsset.isHidden,
            hasAdjustments: phAsset.hasAdjustments,
            modificationDate: phAsset.modificationDate,
            albums: Self.userAlbums(containing: phAsset).map {
                AlbumMembership(id: $0.localIdentifier, title: $0.localizedTitle ?? "")
            },
            title: scriptMetadata.title,
            caption: scriptMetadata.caption,
            keywords: scriptMetadata.keywords
        )
        return MetadataVerification.failures(expected: metadata, actual: actual)
    }

    public func confirmCopyStored(originalIdentifier: String, copyIdentifier: String) async -> CloudConfirmation {
        guard syncedLookupAvailable else {
            return .unconfirmed(localized("This version of macOS can't confirm iCloud sync, so the original was kept."))
        }
        // The original is the canary: if it has a synced iCloud record, the
        // library syncs to iCloud and the copy must become synced too. If the
        // original itself isn't in iCloud, there is no cloud-only copy at risk.
        guard Self.syncedLocalIdentifier(for: originalIdentifier) == originalIdentifier else {
            return .notNeeded
        }
        let deadline = Date().addingTimeInterval(cloudConfirmationTimeout)
        while true {
            if Self.syncedLocalIdentifier(for: copyIdentifier) == copyIdentifier {
                return .confirmed
            }
            if Date() >= deadline || Task.isCancelled {
                break
            }
            try? await Task.sleep(nanoseconds: cloudPollIntervalNanoseconds)
        }
        return .unconfirmed(localized("The copy is still waiting to sync to iCloud. The original was kept."))
    }

    public func originalLiveState(identifier: String) async -> LiveOriginalState? {
        guard let asset = Self.fetchAsset(identifier) else { return nil }
        return LiveOriginalState(
            exists: true,
            modificationDate: asset.modificationDate,
            isFavorite: asset.isFavorite,
            hasAdjustments: asset.hasAdjustments,
            isHidden: asset.isHidden
        )
    }

    public func deleteOriginals(_ identifiers: [String]) async throws -> DeletionOutcome {
        guard !identifiers.isEmpty else { return DeletionOutcome() }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: Self.fetchOptions())
        var assets: [PHAsset] = []
        fetch.enumerateObjects { asset, _, _ in assets.append(asset) }
        let fetchedIDs = Set(assets.map(\.localIdentifier))
        var failed: [String: String] = [:]
        for identifier in identifiers where !fetchedIDs.contains(identifier) {
            failed[identifier] = localized("It's no longer in the library.")
        }
        guard !assets.isEmpty else {
            return DeletionOutcome(deleted: [], failed: failed)
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
            }
        } catch {
            for identifier in identifiers {
                failed[identifier] = localized("Photos error: %@", error.localizedDescription)
            }
            return DeletionOutcome(deleted: [], failed: failed)
        }
        return DeletionOutcome(deleted: Array(fetchedIDs), failed: failed)
    }

    public func verifyOutputKind(identifier: String, kind: MediaKind) async -> Bool {
        guard let asset = Self.fetchAsset(identifier) else { return false }
        switch kind {
        case .livePhoto:
            guard asset.mediaType == .image,
                  asset.mediaSubtypes.contains(.photoLive) else { return false }
            let resources = PHAssetResource.assetResources(for: asset)
            let hasStill = resources.contains { $0.type == .photo || $0.type == .fullSizePhoto }
            let hasMotion = resources.contains {
                $0.type == .pairedVideo || $0.type == .fullSizePairedVideo
            }
            return hasStill && hasMotion
        case .photo:
            return asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive)
        case .video:
            return asset.mediaType == .video
        }
    }

    public func discardCopy(identifier: String) async {
        guard let asset = Self.fetchAsset(identifier) else { return }
        try? await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets([asset] as NSFastEnumeration)
        }
    }

    // MARK: - Cloud sync probe

    /// True when the local identifier resolves to an iCloud record that is
    /// known to be synced. On macOS 27+ this uses PhotoKit's synced-only
    /// lookup; on older systems the selector is absent and the call returns nil.
    private static func syncedLocalIdentifier(for localIdentifier: String) -> String? {
        let library = PHPhotoLibrary.shared()
        let selector = NSSelectorFromString("localIdentifierMappingsForSyncedCloudIdentifiers:")
        guard library.responds(to: selector) else { return nil }
        let mappings = library.cloudIdentifierMappings(forLocalIdentifiers: [localIdentifier])
        guard case .success(let cloud)? = mappings[localIdentifier] else { return nil }

        typealias SyncedLookup = @convention(c) (AnyObject, Selector, NSArray) -> Unmanaged<NSDictionary>
        let implementation = library.method(for: selector)
        let lookup = unsafeBitCast(implementation, to: SyncedLookup.self)
        let raw = lookup(library, selector, [cloud] as NSArray).takeUnretainedValue()
        guard let dictionary = raw as? [AnyHashable: Any] else { return nil }
        for (_, value) in dictionary {
            let object = value as AnyObject
            if let local = object.value(forKey: "localIdentifier") as? String, !local.isEmpty {
                return local
            }
        }
        return nil
    }

    // MARK: - Helpers

    /// Title, caption and keywords for an asset. On macOS 27+ caption and
    /// keywords come from PhotoKit's native metadata; the title (which is not
    /// a PhotoKit field) comes from the read-only database, or Photos
    /// automation when the row is missing or, during verification, differs.
    /// Older systems read all three from the database and fall back to
    /// automation for a missing or differing row, so a lagging database
    /// cannot reject a valid copy.
    private func readScriptMetadata(
        identifier: String,
        phAsset: PHAsset,
        expected: ItemMetadata? = nil
    ) async throws -> PhotosScriptMetadata {
        let database = PhotosDatabaseMetadataReader.scriptMetadata(forIdentifiers: [identifier])[
            PhotosDatabaseFactsReader.bareUUID(identifier)
        ]
        if nativeMetadataAvailable {
            let native = Self.nativeMetadata(for: phAsset)
            let title: String
            if let row = database, expected == nil || row.title == expected?.title {
                title = row.title
            } else {
                title = try await scripting.readMetadata(identifier: identifier).title
            }
            return PhotosScriptMetadata(title: title, caption: native.caption, keywords: native.keywords)
        }
        if let database {
            guard let expected else { return database }
            if database.title == expected.title,
               database.caption == expected.caption,
               Set(database.keywords) == Set(expected.keywords) {
                return database
            }
        }
        return try await scripting.readMetadata(identifier: identifier)
    }

    private static func nativeMetadata(for phAsset: PHAsset) -> PhotosScriptMetadata {
        guard #available(macOS 27.0, *) else { return PhotosScriptMetadata() }
        let extended = phAsset.extendedMetadata
        return PhotosScriptMetadata(caption: extended.caption ?? "", keywords: extended.keywords)
    }

    private func applyNativeMetadata(_ metadata: ItemMetadata, to request: PHAssetCreationRequest) {
        guard nativeMetadataAvailable, #available(macOS 27.0, *) else { return }
        if !metadata.caption.isEmpty { request.caption = metadata.caption }
        for keyword in metadata.keywords { request.addKeyword(keyword) }
    }

    /// `contentType` replaced the deprecated UTI string on macOS 26.
    private static func setType(_ identifier: String?, on options: PHAssetResourceCreationOptions) {
        guard let identifier, let type = UTType(identifier) else { return }
        if #available(macOS 26.0, *) {
            options.contentType = type
        } else {
            options.uniformTypeIdentifier = identifier
        }
    }

    private static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        return options
    }

    private static func fetchAsset(_ identifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: fetchOptions()).firstObject
    }

    private static func userAlbums(containing asset: PHAsset) -> [PHAssetCollection] {
        let result = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        var albums: [PHAssetCollection] = []
        result.enumerateObjects { collection, _, _ in albums.append(collection) }
        return albums
    }

    private static func describe(_ error: Error) -> String {
        if let script = error as? PhotosScriptingError {
            return script.errorDescription ?? localized("Photos automation failed.")
        }
        return error.localizedDescription
    }
}


extension PhotoKitReplacementService: LibraryUndoing {
    /// Undo a replacement: re-import the backed-up original with its original
    /// metadata, verify it, confirm it is stored, and only then remove the
    /// compressed copy through Photos. Any failure removes the restored asset
    /// and keeps the compressed copy.
    public func undo(_ entry: HistoryEntry) async -> UndoOutcome {
        guard entry.outcome == .replaced, let undo = entry.undo, let copyIdentifier = entry.copyIdentifier else {
            return .failed(localized("This entry can't be undone."))
        }
        let backupURL = URL(fileURLWithPath: undo.backupPath)
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            return .failed(localized("The original backup is no longer available."))
        }
        guard Self.fetchAsset(copyIdentifier) != nil else {
            return .failed(localized("The compressed copy is no longer in Photos."))
        }
        let isLive = undo.originalKind == MediaKind.livePhoto.rawValue
        let backupIsVideo = undo.originalKind == MediaKind.video.rawValue
            || entry.kind == MediaKind.video.rawValue
        let kind: MediaKind = isLive ? .livePhoto : (backupIsVideo ? .video : .photo)
        let typeIdentifier = UTType(filenameExtension: backupURL.pathExtension)?.identifier
            ?? (kind == .video ? "com.apple.quicktime-movie" : "public.heic")
        let motionBackupURL: URL? = {
            guard isLive, let path = undo.backupMotionPath else { return nil }
            let url = URL(fileURLWithPath: path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }()
        if isLive && motionBackupURL == nil {
            return .failed(localized("The original Live Photo's backup is incomplete."))
        }
        let asset = AssetSnapshot(
            localIdentifier: entry.assetIdentifier,
            creationDate: entry.creationDate,
            pixelWidth: entry.pixelWidth,
            pixelHeight: entry.pixelHeight,
            isVideo: kind == .video,
            duration: entry.duration,
            isLivePhoto: isLive,
            byteSize: entry.sourceBytes,
            uniformTypeIdentifier: typeIdentifier
        )
        let context = ReplacementContext(
            original: asset, metadata: undo.metadata, copyURL: backupURL,
            copyTypeIdentifier: typeIdentifier, kind: kind,
            copyPairedVideoURL: motionBackupURL,
            copyPairedVideoTypeIdentifier: motionBackupURL == nil ? nil : "com.apple.quicktime-movie"
        )
        let restoredIdentifier: String
        do {
            restoredIdentifier = try await createCopy(context)
        } catch {
            return .failed(localized("The original couldn't be restored. %@", Self.describe(error)))
        }
        guard await verifyOutputKind(identifier: restoredIdentifier, kind: kind) else {
            await discardCopy(identifier: restoredIdentifier)
            return .failed(localized("Photos didn't keep the restored original as a Live Photo."))
        }
        let issues: [MetadataIssue]
        do {
            issues = try await verifyCopy(identifier: restoredIdentifier, matches: undo.metadata)
        } catch {
            await discardCopy(identifier: restoredIdentifier)
            return .failed(localized("The restored original couldn't be checked. %@", Self.describe(error)))
        }
        if let issue = issues.first {
            await discardCopy(identifier: restoredIdentifier)
            return .failed(localized("The restored original didn't keep all its details: %@.", issue.readableReason))
        }
        let confirmation = await confirmCopyStored(
            originalIdentifier: copyIdentifier, copyIdentifier: restoredIdentifier
        )
        if case .unconfirmed(let message) = confirmation {
            await discardCopy(identifier: restoredIdentifier)
            return .failed(message.isEmpty ? localized("The restored original isn't confirmed in iCloud yet.") : message)
        }
        do {
            let outcome = try await deleteOriginals([copyIdentifier])
            guard outcome.deleted.contains(copyIdentifier) else {
                await discardCopy(identifier: restoredIdentifier)
                let detail = outcome.failed[copyIdentifier] ?? localized("It wasn't removed.")
                return .failed(localized("The compressed copy couldn't be removed. %@", detail))
            }
        } catch {
            await discardCopy(identifier: restoredIdentifier)
            return .failed(localized("The compressed copy couldn't be removed. %@", Self.describe(error)))
        }
        return .restored(restoredIdentifier: restoredIdentifier)
    }
}
