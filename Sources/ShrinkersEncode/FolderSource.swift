import AVFoundation
import Foundation
import ImageIO
import ShrinkersCore
import UniformTypeIdentifiers

/// Secondary source: a plain local folder (including a Google Drive / Dropbox
/// synced folder). No account, no API — files are listed read-only and sized
/// from the file system. Nothing in the folder changes during a scan.
public final class FolderLibraryScanner: LibraryLoader, LibraryAccess, ProgressiveLibraryLoader, @unchecked Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    public func currentStatus() async -> LibraryAccessStatus { .granted }
    public func requestAccess() async -> LibraryAccessStatus { .granted }

    public func loadAll() async throws -> [AssetSnapshot] {
        try await loadAll(reusing: [], progress: { _ in })
    }

    public func loadAll(
        reusing cached: [AssetSnapshot],
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> [AssetSnapshot] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .fileSizeKey, .creationDateKey,
            .contentModificationDateKey, .contentTypeKey,
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw ReplacementError.exportFailed(localized("The folder couldn't be read."))
        }

        var candidates: [(url: URL, type: UTType, byteSize: Int64, creation: Date?, modified: Date?)] = []
        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0,
                  let type = values.contentType else { continue }
            let isVideo = type.conforms(to: .movie) || type.conforms(to: .video)
            let isPhoto = !isVideo && type.conforms(to: .image)
            guard isVideo || isPhoto else { continue }
            candidates.append((
                url, type, Int64(size), values.creationDate, values.contentModificationDate
            ))
        }

        guard !candidates.isEmpty else {
            progress(ScanProgress(activity: .finishing, completed: 0, total: 0, estimatedRemaining: 0))
            return []
        }

        progress(ScanProgress(
            activity: .measuring, completed: 0, total: candidates.count,
            reusedCount: 0, estimatedRemaining: nil
        ))
        var estimator = ScanETAEstimator()
        estimator.start()
        var lastEmit = CFAbsoluteTimeGetCurrent()
        var snapshots: [AssetSnapshot] = []
        snapshots.reserveCapacity(candidates.count)

        for (offset, candidate) in candidates.enumerated() {
            if Task.isCancelled { break }
            let url = candidate.url
            let byteSize = candidate.byteSize
            do {
                let isVideo = candidate.type.conforms(to: .movie) || candidate.type.conforms(to: .video)
                if isVideo {
                    let facts = try await MediaProbe.videoFacts(at: url, byteSize: byteSize)
                    guard facts.pixelWidth > 0, facts.pixelHeight > 0, facts.duration > 0 else { continue }
                    snapshots.append(AssetSnapshot(
                        localIdentifier: url.standardizedFileURL.path,
                        creationDate: candidate.creation,
                        pixelWidth: facts.pixelWidth,
                        pixelHeight: facts.pixelHeight,
                        isVideo: true,
                        duration: facts.duration,
                        byteSize: byteSize,
                        modificationDate: candidate.modified,
                        uniformTypeIdentifier: candidate.type.identifier
                    ))
                } else {
                    let facts = try MediaProbe.photoFacts(at: url, byteSize: byteSize)
                    // Malformed or incomplete images are skipped instead of
                    // being offered for compression.
                    _ = try MediaProbe.decodePhotoFully(at: url)
                    snapshots.append(AssetSnapshot(
                        localIdentifier: url.standardizedFileURL.path,
                        creationDate: candidate.creation,
                        pixelWidth: facts.pixelWidth,
                        pixelHeight: facts.pixelHeight,
                        byteSize: byteSize,
                        modificationDate: candidate.modified,
                        uniformTypeIdentifier: candidate.type.identifier
                    ))
                }
            } catch {
                // Skip unreadable/malformed files; still count progress below.
            }
            let completed = offset + 1
            let now = CFAbsoluteTimeGetCurrent()
            if completed == candidates.count || now - lastEmit >= 0.1 {
                let eta = estimator.update(completed: completed, total: candidates.count)
                progress(ScanProgress(
                    activity: .measuring, completed: completed, total: candidates.count,
                    reusedCount: 0, estimatedRemaining: eta
                ))
                lastEmit = now
            }
        }
        progress(ScanProgress(
            activity: .finishing, completed: candidates.count, total: candidates.count,
            reusedCount: 0, estimatedRemaining: 0
        ))
        return snapshots
    }
}

/// Exposes a folder file directly as the converter's input. Read-only: the
/// original is never written to.
public struct FolderOriginalExporter: OriginalExporting {
    public init() {}

    public func exportOriginal(for asset: AssetSnapshot, into directory: URL) async throws -> ExportedOriginal {
        let url = URL(fileURLWithPath: asset.localIdentifier)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ReplacementError.exportFailed(localized("The original is no longer on disk."))
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let type = asset.uniformTypeIdentifier
            ?? UTType(filenameExtension: url.pathExtension)?.identifier
            ?? "public.data"
        return ExportedOriginal(
            url: url, kind: asset.kind,
            uniformTypeIdentifier: type, byteSize: size > 0 ? size : (asset.knownByteSize ?? 0)
        )
    }
}

/// Folder replacement: the verified copy is written next to the original as
/// `<name>-shrunk.<ext>` with the original's timestamps, and only then does
/// the original go to the Trash (recoverable). No Photos involvement.
public final class FolderReplacementService: ItemMetadataProviding, PhotosReplacing, @unchecked Sendable {
    private let lock = NSLock()
    private var createdMetadata: [String: ItemMetadata] = [:]
    private let trashItem: @Sendable (URL) throws -> Void

    public init(trashItem: @escaping @Sendable (URL) throws -> Void = FolderReplacementService.defaultTrash) {
        self.trashItem = trashItem
    }

    public static let defaultTrash: @Sendable (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public func metadata(for asset: AssetSnapshot) async throws -> ItemMetadata {
        let url = URL(fileURLWithPath: asset.localIdentifier)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ReplacementError.metadataUnreadable(localized("The original is no longer on disk."))
        }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return ItemMetadata(
            creationDate: values?.creationDate,
            location: nil,
            isFavorite: false,
            isHidden: false,
            hasAdjustments: false,
            modificationDate: values?.contentModificationDate,
            albums: [],
            title: "",
            caption: "",
            keywords: []
        )
    }

    public func createCopy(_ context: ReplacementContext) async throws -> String {
        let originalURL = URL(fileURLWithPath: context.original.localIdentifier)
        let directory = originalURL.deletingLastPathComponent()
        let stem = originalURL.deletingPathExtension().lastPathComponent
        let ext = context.copyURL.pathExtension
        var destination = directory.appendingPathComponent("\(stem)-shrunk.\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(stem)-shrunk-\(counter).\(ext)")
            counter += 1
        }
        do {
            try FileManager.default.copyItem(at: context.copyURL, to: destination)
        } catch {
            throw ReplacementError.copyRejected(localized("The copy couldn't be written next to the original."))
        }

        var attributes: [FileAttributeKey: Any] = [:]
        if let creation = context.metadata.creationDate { attributes[.creationDate] = creation }
        if let modification = context.metadata.modificationDate { attributes[.modificationDate] = modification }
        if !attributes.isEmpty {
            try? FileManager.default.setAttributes(attributes, ofItemAtPath: destination.path)
        }

        lock.withLock {
            createdMetadata[destination.path] = context.metadata
        }
        return destination.path
    }

    public func verifyCopy(identifier: String, matches metadata: ItemMetadata) async throws -> [MetadataIssue] {
        let url = URL(fileURLWithPath: identifier)
        guard FileManager.default.fileExists(atPath: url.path) else { return [.copyMissing] }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let actual = ItemMetadata(
            creationDate: values?.creationDate,
            location: nil,
            isFavorite: false,
            isHidden: false,
            hasAdjustments: false,
            modificationDate: values?.contentModificationDate,
            albums: [],
            title: "",
            caption: "",
            keywords: []
        )
        return MetadataVerification.failures(expected: metadata, actual: actual)
    }

    public func confirmCopyStored(originalIdentifier: String, copyIdentifier: String) async -> CloudConfirmation {
        .notNeeded
    }

    public func originalLiveState(identifier: String) async -> LiveOriginalState? {
        let url = URL(fileURLWithPath: identifier)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return LiveOriginalState(
            exists: true,
            modificationDate: values?.contentModificationDate,
            isFavorite: false,
            hasAdjustments: false,
            isHidden: false
        )
    }

    public func deleteOriginals(_ identifiers: [String]) async throws -> DeletionOutcome {
        var deleted: [String] = []
        var failed: [String: String] = [:]
        for identifier in identifiers {
            let url = URL(fileURLWithPath: identifier)
            guard FileManager.default.fileExists(atPath: url.path) else {
                failed[identifier] = localized("It's no longer on disk.")
                continue
            }
            do {
                try trashItem(url)
                deleted.append(identifier)
            } catch {
                failed[identifier] = error.localizedDescription
            }
        }
        return DeletionOutcome(deleted: deleted, failed: failed)
    }

    public func discardCopy(identifier: String) async {
        let known = lock.withLock { createdMetadata.removeValue(forKey: identifier) != nil }
        guard known else { return }
        try? FileManager.default.removeItem(atPath: identifier)
    }
}


extension FolderReplacementService: LibraryUndoing {
    /// Undo a folder replacement: put the backed-up original back at its
    /// path with its timestamps, then move the compressed copy to the Trash.
    public func undo(_ entry: HistoryEntry) async -> UndoOutcome {
        guard entry.outcome == .replaced, let undo = entry.undo, let copyIdentifier = entry.copyIdentifier else {
            return .failed(localized("This entry can't be undone."))
        }
        let backupURL = URL(fileURLWithPath: undo.backupPath)
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            return .failed(localized("The original backup is no longer available."))
        }
        let originalURL = URL(fileURLWithPath: entry.assetIdentifier)
        guard !FileManager.default.fileExists(atPath: originalURL.path) else {
            return .failed(localized("A file already exists at the original path."))
        }
        let copyURL = URL(fileURLWithPath: copyIdentifier)
        guard FileManager.default.fileExists(atPath: copyURL.path) else {
            return .failed(localized("The compressed copy is no longer on disk."))
        }
        do {
            try FileManager.default.copyItem(at: backupURL, to: originalURL)
        } catch {
            return .failed(localized("The original couldn't be restored to its folder."))
        }
        var attributes: [FileAttributeKey: Any] = [:]
        if let creation = undo.metadata.creationDate { attributes[.creationDate] = creation }
        if let modification = undo.metadata.modificationDate { attributes[.modificationDate] = modification }
        if !attributes.isEmpty {
            try? FileManager.default.setAttributes(attributes, ofItemAtPath: originalURL.path)
        }
        do {
            try trashItem(copyURL)
        } catch {
            try? FileManager.default.removeItem(atPath: originalURL.path)
            return .failed(localized("The compressed copy couldn't be moved to the Trash."))
        }
        return .restored(restoredIdentifier: originalURL.path)
    }
}
