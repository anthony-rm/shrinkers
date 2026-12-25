import Foundation

public struct DeletionOutcome: Equatable, Sendable {
    public var deleted: [String]
    public var failed: [String: String]

    public init(deleted: [String] = [], failed: [String: String] = [:]) {
        self.deleted = deleted
        self.failed = failed
    }
}

public enum ReplacementError: Error, Equatable, Sendable, LocalizedError {
    case exportFailed(String)
    case compressFailed(String)
    case copyRejected(String)
    case metadataUnreadable(String)
    case deleteFailed(String)

    public var readableReason: String {
        switch self {
        case .exportFailed(let reason): return reason
        case .compressFailed(let reason): return reason
        case .copyRejected(let reason): return reason
        case .metadataUnreadable(let reason): return reason
        case .deleteFailed(let reason): return reason
        }
    }

    public var errorDescription: String? { readableReason }
}

/// The original exported from Photos (or another source) into a staging file
/// the converter can read.
public struct ExportedOriginal: Codable, Equatable, Sendable {
    public let url: URL
    public let kind: MediaKind
    public let uniformTypeIdentifier: String?
    public let byteSize: Int64
    /// Present for Live Photos. `url` is the still; this is the paired motion
    /// clip exported at the same version. `byteSize` is the sum of both files.
    public let pairedVideoURL: URL?
    public let pairedVideoTypeIdentifier: String?
    public let pairedVideoByteSize: Int64?

    public init(
        url: URL,
        kind: MediaKind,
        uniformTypeIdentifier: String?,
        byteSize: Int64,
        pairedVideoURL: URL? = nil,
        pairedVideoTypeIdentifier: String? = nil,
        pairedVideoByteSize: Int64? = nil
    ) {
        self.url = url
        self.kind = kind
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.byteSize = byteSize
        self.pairedVideoURL = pairedVideoURL
        self.pairedVideoTypeIdentifier = pairedVideoTypeIdentifier
        self.pairedVideoByteSize = pairedVideoByteSize
    }
}

public protocol OriginalExporting: Sendable {
    func exportOriginal(for asset: AssetSnapshot, into directory: URL) async throws -> ExportedOriginal
}

/// Optional exporter capability: report an iCloud download before the local
/// encode starts, so the stage can say what it is waiting for.
public protocol ExportProgressReporting: AnyObject, Sendable {
    func setProgressHandler(_ handler: (@Sendable (Double) -> Void)?)
}

public protocol MediaCompressing: Sendable {
    /// Encode `original` into `outputURL`. The converter decides codec,
    /// bitrate and quality; Core decides the destination and extension.
    /// `trimRange` (videos only) keeps just that slice of the timeline.
    func compress(
        original: ExportedOriginal,
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        trimRange: TrimRange?,
        outputURL: URL
    ) async throws

    /// Encode a Live Photo: the still to `stillOutputURL` (using a motion
    /// frame when `plan.stillFrameTime` is set) and, for `.compressLivePhoto`,
    /// the paired motion clip to `motionOutputURL`.
    func compressLivePhoto(
        original: ExportedOriginal,
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        plan: LivePhotoPlan,
        stillOutputURL: URL,
        motionOutputURL: URL?
    ) async throws
}

public extension MediaCompressing {
    /// Pre-trim call shape; keeps existing callers and test doubles working.
    func compress(
        original: ExportedOriginal,
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        outputURL: URL
    ) async throws {
        try await compress(
            original: original, asset: asset, preset: preset, overrides: overrides,
            photoFormat: photoFormat, trimRange: nil, outputURL: outputURL
        )
    }

    func compressLivePhoto(
        original: ExportedOriginal,
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        plan: LivePhotoPlan,
        stillOutputURL: URL,
        motionOutputURL: URL?
    ) async throws {
        throw ReplacementError.compressFailed(localized("This compressor can't process Live Photos."))
    }
}

public protocol CopyVerifying: Sendable {
    func verify(original: ExportedOriginal, copyURL: URL, kind: MediaKind) async -> VerificationReport

    /// When `downscales4KTo1080p` is true, a 4K source is expected to come
    /// back at the 1080p target dimensions instead of its original size.
    func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool
    ) async -> VerificationReport

    /// Both explicit dimension opt-ins: video 4K→1080p and photo 12 MP.
    func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool,
        photoDownscalesTo12MP: Bool
    ) async -> VerificationReport

    /// Both dimension opt-ins plus a trimmed video's expected duration
    /// (nil keeps the original's duration requirement).
    func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool,
        photoDownscalesTo12MP: Bool,
        expectedDuration: TimeInterval?
    ) async -> VerificationReport

    /// Verify a Live Photo output: still (against the original still or a
    /// selected motion frame) and, when motion is kept, the paired video.
    func verifyLivePhoto(
        original: ExportedOriginal,
        copyURL: URL,
        motionCopyURL: URL?,
        plan: LivePhotoPlan
    ) async -> VerificationReport
}

public extension CopyVerifying {
    func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool
    ) async -> VerificationReport {
        await verify(original: original, copyURL: copyURL, kind: kind)
    }

    func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool,
        photoDownscalesTo12MP: Bool
    ) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p
        )
    }

    func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool,
        photoDownscalesTo12MP: Bool,
        expectedDuration: TimeInterval?
    ) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p,
            photoDownscalesTo12MP: photoDownscalesTo12MP
        )
    }

    func verifyLivePhoto(
        original: ExportedOriginal,
        copyURL: URL,
        motionCopyURL: URL?,
        plan: LivePhotoPlan
    ) async -> VerificationReport {
        VerificationReport(
            failures: [.unreadable(localized("Live Photo verification isn't available."))],
            original: nil,
            copy: nil
        )
    }
}

public protocol ItemMetadataProviding: Sendable {
    func metadata(for asset: AssetSnapshot) async throws -> ItemMetadata
}

public protocol PhotosReplacing: Sendable {
    /// Create the copy as a new Photos asset carrying the metadata. Returns
    /// the new asset's local identifier. Must remove any partial copy on throw.
    func createCopy(_ context: ReplacementContext) async throws -> String

    /// Read the new asset back and report every field that does not match.
    func verifyCopy(identifier: String, matches metadata: ItemMetadata) async throws -> [MetadataIssue]

    /// Whether deleting the original is safe from the iCloud point of view.
    func confirmCopyStored(originalIdentifier: String, copyIdentifier: String) async -> CloudConfirmation

    /// Re-read the original's mutable state right before deletion.
    func originalLiveState(identifier: String) async -> LiveOriginalState?

    /// Move originals to Recently Deleted via Photos.
    func deleteOriginals(_ identifiers: [String]) async throws -> DeletionOutcome

    /// Best-effort removal of a copy this app created when a later gate failed.
    func discardCopy(identifier: String) async

    /// Confirm the asset Photos created has the expected media kind, including
    /// that a compressed Live Photo stayed a paired Live Photo.
    func verifyOutputKind(identifier: String, kind: MediaKind) async -> Bool
}

public extension PhotosReplacing {
    func verifyOutputKind(identifier: String, kind: MediaKind) async -> Bool { true }
}

public struct ReplacementServices: Sendable {
    public let exporter: OriginalExporting
    public let compressor: MediaCompressing
    public let verifier: CopyVerifying
    public let metadata: ItemMetadataProviding
    public let photos: PhotosReplacing
    public let history: HistoryLog
    public let stagingRoot: URL
    public let backupStore: UndoBackupStore
    public let undoer: (any LibraryUndoing)?
    public let sourceIsFolder: Bool

    public init(
        exporter: OriginalExporting,
        compressor: MediaCompressing,
        verifier: CopyVerifying,
        metadata: ItemMetadataProviding,
        photos: PhotosReplacing,
        history: HistoryLog,
        stagingRoot: URL = ReplacementServices.defaultStagingRoot(),
        backupStore: UndoBackupStore = UndoBackupStore(),
        undoer: (any LibraryUndoing)? = nil,
        sourceIsFolder: Bool = false
    ) {
        self.exporter = exporter
        self.compressor = compressor
        self.verifier = verifier
        self.metadata = metadata
        self.photos = photos
        self.history = history
        self.stagingRoot = stagingRoot
        self.backupStore = backupStore
        self.undoer = undoer
        self.sourceIsFolder = sourceIsFolder
    }

    public static func defaultStagingRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Shrinkers", isDirectory: true)
            .appendingPathComponent("Staging", isDirectory: true)
    }

    /// For scan-only use and tests that never run the queue: every step
    /// refuses honestly instead of pretending to compress.
    public static func disabled() -> ReplacementServices {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-disabled-\(UUID().uuidString)", isDirectory: true)
        let history = HistoryLog(fileURL: temp.appendingPathComponent("History.json"))
        return ReplacementServices(
            exporter: UnavailableExporter(),
            compressor: UnavailableCompressor(),
            verifier: UnavailableVerifier(),
            metadata: UnavailableMetadata(),
            photos: UnavailablePhotos(),
            history: history,
            stagingRoot: temp.appendingPathComponent("Staging", isDirectory: true),
            backupStore: UndoBackupStore(root: temp.appendingPathComponent("Backups", isDirectory: true)),
            undoer: nil,
            sourceIsFolder: false
        )
    }
}

private struct UnavailableExporter: OriginalExporting {
    func exportOriginal(for asset: AssetSnapshot, into directory: URL) async throws -> ExportedOriginal {
        throw ReplacementError.exportFailed(localized("Compression isn't available in this build."))
    }
}

private struct UnavailableCompressor: MediaCompressing {
    func compress(original: ExportedOriginal, asset: AssetSnapshot, preset: Preset,
                  overrides: EncodingOverrides, photoFormat: PhotoOutputFormat,
                  trimRange: TrimRange?, outputURL: URL) async throws {
        throw ReplacementError.compressFailed(localized("Compression isn't available in this build."))
    }
}

private struct UnavailableVerifier: CopyVerifying {
    func verify(original: ExportedOriginal, copyURL: URL, kind: MediaKind) async -> VerificationReport {
        VerificationReport(failures: [.copyMissing], original: nil, copy: nil)
    }
}

private struct UnavailableMetadata: ItemMetadataProviding {
    func metadata(for asset: AssetSnapshot) async throws -> ItemMetadata {
        throw ReplacementError.metadataUnreadable(localized("Photos access isn't available in this build."))
    }
}

private struct UnavailablePhotos: PhotosReplacing {
    func createCopy(_ context: ReplacementContext) async throws -> String {
        throw ReplacementError.copyRejected(localized("Photos access isn't available in this build."))
    }
    func verifyCopy(identifier: String, matches metadata: ItemMetadata) async throws -> [MetadataIssue] {
        [.copyMissing]
    }
    func confirmCopyStored(originalIdentifier: String, copyIdentifier: String) async -> CloudConfirmation {
        .unconfirmed(localized("Photos access isn't available in this build."))
    }
    func originalLiveState(identifier: String) async -> LiveOriginalState? { nil }
    func deleteOriginals(_ identifiers: [String]) async throws -> DeletionOutcome {
        DeletionOutcome(deleted: [], failed: Dictionary(uniqueKeysWithValues: identifiers.map { ($0, "unavailable") }))
    }
    func discardCopy(identifier: String) async {}
}

/// A compressed, verified copy waiting for the user's decision. The original
/// is untouched until `replace(prepared:)` is called.
public struct PreparedItem: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let asset: AssetSnapshot
    public let metadata: ItemMetadata
    public let original: ExportedOriginal
    public let copyURL: URL
    public let copyTypeIdentifier: String
    public let sourceBytes: Int64
    public let copyBytes: Int64
    public let originalFacts: MediaFacts?
    public let copyFacts: MediaFacts?
    public let estimatedSavingsBytes: Int64
    public let preset: Preset
    public let photoFormat: PhotoOutputFormat
    public let stagingDirectory: URL
    /// Output facts and Live Photo plan; optional so prepared runs saved
    /// before these fields existed still decode.
    public let outputKind: MediaKind?
    public let livePhotoAction: LivePhotoAction?
    public let livePhotoStillFrameTime: TimeInterval?
    public let copyMotionURL: URL?
    /// Set when this copy was trimmed from the original video; persisted
    /// runs from before trimming decode it as nil.
    public let trimRange: TrimRange?

    public init(
        id: String,
        asset: AssetSnapshot,
        metadata: ItemMetadata,
        original: ExportedOriginal,
        copyURL: URL,
        copyTypeIdentifier: String,
        sourceBytes: Int64,
        copyBytes: Int64,
        originalFacts: MediaFacts?,
        copyFacts: MediaFacts?,
        estimatedSavingsBytes: Int64,
        preset: Preset,
        photoFormat: PhotoOutputFormat,
        stagingDirectory: URL,
        outputKind: MediaKind? = nil,
        livePhotoAction: LivePhotoAction? = nil,
        livePhotoStillFrameTime: TimeInterval? = nil,
        copyMotionURL: URL? = nil,
        trimRange: TrimRange? = nil
    ) {
        self.id = id
        self.asset = asset
        self.metadata = metadata
        self.original = original
        self.copyURL = copyURL
        self.copyTypeIdentifier = copyTypeIdentifier
        self.sourceBytes = sourceBytes
        self.copyBytes = copyBytes
        self.originalFacts = originalFacts
        self.copyFacts = copyFacts
        self.estimatedSavingsBytes = estimatedSavingsBytes
        self.preset = preset
        self.photoFormat = photoFormat
        self.stagingDirectory = stagingDirectory
        self.outputKind = outputKind
        self.livePhotoAction = livePhotoAction
        self.livePhotoStillFrameTime = livePhotoStillFrameTime
        self.copyMotionURL = copyMotionURL
        self.trimRange = trimRange
    }

    public var resolvedOutputKind: MediaKind {
        outputKind ?? asset.kind
    }

    public var savedBytes: Int64 {
        max(0, sourceBytes - copyBytes)
    }
}

public enum PrepareOutcome: Equatable, Sendable {
    case prepared(PreparedItem)
    case kept(ItemRunResult)
}

public enum KeptFailure: String, Codable, Equatable, Sendable {
    /// The compressed copy was not smaller than the original.
    case notSmaller
}

public struct ItemRunResult: Codable, Identifiable, Equatable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        case replaced(copyIdentifier: String, copyBytes: Int64)
        case kept(reason: String)
    }

    public let id: String
    public let asset: AssetSnapshot
    public let estimatedSavingsBytes: Int64
    public let sourceBytes: Int64
    public let outcome: Outcome
    public let historyWarning: String?
    /// Set when a keep happened because the copy failed a specific gate.
    public let failure: KeptFailure?

    public init(
        id: String,
        asset: AssetSnapshot,
        estimatedSavingsBytes: Int64,
        sourceBytes: Int64,
        outcome: Outcome,
        historyWarning: String? = nil,
        failure: KeptFailure? = nil
    ) {
        self.id = id
        self.asset = asset
        self.estimatedSavingsBytes = estimatedSavingsBytes
        self.sourceBytes = sourceBytes
        self.outcome = outcome
        self.historyWarning = historyWarning
        self.failure = failure
    }

    public var isReplaced: Bool {
        if case .replaced = outcome { return true }
        return false
    }

    public var copyBytes: Int64? {
        if case .replaced(_, let bytes) = outcome { return bytes }
        return nil
    }

    public var savedBytes: Int64 {
        guard case .replaced(_, let copyBytes) = outcome else { return 0 }
        return max(0, sourceBytes - copyBytes)
    }

    public var keptReason: String? {
        if case .kept(let reason) = outcome { return reason }
        return nil
    }
}

public struct RunSummary: Equatable, Sendable {
    public let results: [ItemRunResult]
    public let plannedCount: Int
    public let stoppedEarly: Bool

    public init(results: [ItemRunResult], plannedCount: Int, stoppedEarly: Bool) {
        self.results = results
        self.plannedCount = plannedCount
        self.stoppedEarly = stoppedEarly
    }

    public var replacedCount: Int { results.filter(\.isReplaced).count }
    public var keptCount: Int { results.count - replacedCount }
    public var savedBytes: Int64 { results.reduce(Int64(0)) { $0 + $1.savedBytes } }
    public var estimatedSavingsBytes: Int64 { results.reduce(Int64(0)) { $0 + $1.estimatedSavingsBytes } }
    public var historyWarnings: [String] { results.compactMap(\.historyWarning) }
}

/// A compressed copy that has not been verified yet. `verify(_:)` turns it
/// into a `PreparedItem` or a kept result, so the flow can overlap one item's
/// verification (a full decode) with the next item's encode.
public struct PreparedDraft: Sendable {
    public let id: String
    public let asset: AssetSnapshot
    public let metadata: ItemMetadata
    public let original: ExportedOriginal
    public let copyURL: URL
    public let copyTypeIdentifier: String
    public let sourceBytes: Int64
    public let estimatedSavingsBytes: Int64
    public let preset: Preset
    public let photoFormat: PhotoOutputFormat
    public let stagingDirectory: URL
    public let outputKind: MediaKind
    public let livePhotoAction: LivePhotoAction?
    public let livePhotoStillFrameTime: TimeInterval?
    public let copyMotionURL: URL?
    public let downscales4KTo1080p: Bool
    public let photoDownscalesTo12MP: Bool
    public let trimRange: TrimRange?
}

public enum DraftOutcome: Sendable {
    case drafted(PreparedDraft)
    case kept(ItemRunResult)
}

/// Two-step, fail-closed replacement pipeline.
///
/// `prepare` exports the original, encodes the copy and verifies it: the
/// library is never touched, so the user can inspect the copy side by side.
/// `replace` imports the verified copy into Photos, verifies its metadata and
/// iCloud status, backs up the original for undo, re-checks the original and
/// only then deletes it. Any failure keeps the original and discards a copy
/// this run created.
public struct ReplacementPipeline: Sendable {
    public let services: ReplacementServices

    public init(services: ReplacementServices) {
        self.services = services
    }

    // MARK: - Prepare

    public func prepare(
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        photoFormat: PhotoOutputFormat,
        estimatedSavingsBytes: Int64,
        stagingDirectory: URL,
        livePhotoPlan: LivePhotoPlan? = nil,
        trimRange: TrimRange? = nil
    ) async -> PrepareOutcome {
        switch await prepareDraft(
            asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
            estimatedSavingsBytes: estimatedSavingsBytes, stagingDirectory: stagingDirectory,
            livePhotoPlan: livePhotoPlan, trimRange: trimRange
        ) {
        case .kept(let result):
            return .kept(result)
        case .drafted(let draft):
            return await verify(draft)
        }
    }

    public func prepareDraft(
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        photoFormat: PhotoOutputFormat,
        estimatedSavingsBytes: Int64,
        stagingDirectory: URL,
        livePhotoPlan: LivePhotoPlan? = nil,
        trimRange: TrimRange? = nil
    ) async -> DraftOutcome {
        let itemDirectory = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: true)
        } catch {
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: asset.knownByteSize ?? 0,
                reason: localized("Couldn't prepare a staging folder.")
            ))
        }

        let resolvedTrimRange: TrimRange?
        if let trimRange {
            guard asset.kind == .video, livePhotoPlan == nil else {
                Self.cleanup(itemDirectory)
                return .kept(recordKept(
                    asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                    sourceBytes: asset.knownByteSize ?? 0,
                    reason: localized("Only videos can be trimmed.")
                ))
            }
            guard let resolved = trimRange.resolved(forTotalDuration: asset.duration) else {
                Self.cleanup(itemDirectory)
                return .kept(recordKept(
                    asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                    sourceBytes: asset.knownByteSize ?? 0,
                    reason: localized("Choose a trim range that keeps at least 0.5 seconds and removes something.")
                ))
            }
            resolvedTrimRange = resolved
        } else {
            resolvedTrimRange = nil
        }

        if asset.kind == .livePhoto && livePhotoPlan == nil {
            Self.cleanup(itemDirectory)
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: asset.knownByteSize ?? 0,
                reason: localized("Choose how to handle this Live Photo.")
            ))
        }
        if asset.kind != .livePhoto && livePhotoPlan != nil {
            Self.cleanup(itemDirectory)
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: asset.knownByteSize ?? 0,
                reason: localized("This item isn't a Live Photo.")
            ))
        }
        if asset.kind == .livePhoto && asset.hasAdjustments {
            Self.cleanup(itemDirectory)
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: asset.knownByteSize ?? 0,
                reason: localized("Edited Live Photos are skipped.")
            ))
        }
        let metadata: ItemMetadata
        do {
            metadata = try await services.metadata.metadata(for: asset)
        } catch {
            Self.cleanup(itemDirectory)
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: asset.knownByteSize ?? 0,
                reason: localized("Couldn't read the original's metadata. %@", Self.describe(error))
            ))
        }

        let exported: ExportedOriginal
        do {
            exported = try await services.exporter.exportOriginal(for: asset, into: itemDirectory)
        } catch {
            Self.cleanup(itemDirectory)
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: asset.knownByteSize ?? 0,
                reason: localized("Couldn't read the original. %@", Self.describe(error))
            ))
        }
        let sourceBytes = exported.byteSize > 0 ? exported.byteSize : (asset.knownByteSize ?? 0)

        let outputKind: MediaKind = livePhotoPlan?.action.outputKind ?? asset.kind
        let outputTypeIdentifier: String
        let outputExtension: String
        if outputKind == .video {
            outputTypeIdentifier = "com.apple.quicktime-movie"
            outputExtension = "mov"
        } else {
            outputTypeIdentifier = photoFormat.outputTypeIdentifier(forOriginal: exported.uniformTypeIdentifier)
            outputExtension = photoFormat.fileExtension(forOriginal: exported.uniformTypeIdentifier)
        }
        let outputURL = itemDirectory.appendingPathComponent("copy.\(outputExtension)")
        let motionOutputURL: URL? = {
            guard let livePhotoPlan, livePhotoPlan.action == .compressLivePhoto else { return nil }
            return itemDirectory.appendingPathComponent("copy-motion.mov")
        }()

        do {
            if let livePhotoPlan {
                try await services.compressor.compressLivePhoto(
                    original: exported, asset: asset, preset: preset, overrides: overrides,
                    photoFormat: photoFormat, plan: livePhotoPlan,
                    stillOutputURL: outputURL, motionOutputURL: motionOutputURL
                )
            } else {
                try await services.compressor.compress(
                    original: exported, asset: asset, preset: preset, overrides: overrides,
                    photoFormat: photoFormat, trimRange: resolvedTrimRange, outputURL: outputURL
                )
            }
        } catch {
            Self.cleanup(itemDirectory)
            return .kept(recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
                sourceBytes: sourceBytes,
                reason: localized("Couldn't compress the file. %@", Self.describe(error))
            ))
        }

        return .drafted(PreparedDraft(
            id: asset.localIdentifier,
            asset: asset,
            metadata: metadata,
            original: exported,
            copyURL: outputURL,
            copyTypeIdentifier: outputTypeIdentifier,
            sourceBytes: sourceBytes,
            estimatedSavingsBytes: estimatedSavingsBytes,
            preset: preset,
            photoFormat: photoFormat,
            stagingDirectory: itemDirectory,
            outputKind: outputKind,
            livePhotoAction: livePhotoPlan?.action,
            livePhotoStillFrameTime: livePhotoPlan?.stillFrameTime,
            copyMotionURL: motionOutputURL,
            downscales4KTo1080p: outputKind == .video
                && overrides.resolvedDownscale4KTo1080p(for: preset),
            photoDownscalesTo12MP: outputKind == .photo
                && overrides.resolvedDownscalePhotos(for: preset),
            trimRange: resolvedTrimRange
        ))
    }

    public func verify(_ draft: PreparedDraft) async -> PrepareOutcome {
        let verification: VerificationReport
        if let action = draft.livePhotoAction {
            verification = await services.verifier.verifyLivePhoto(
                original: draft.original, copyURL: draft.copyURL,
                motionCopyURL: draft.copyMotionURL,
                plan: LivePhotoPlan(action: action, stillFrameTime: draft.livePhotoStillFrameTime)
            )
        } else {
            verification = await services.verifier.verify(
                original: draft.original, copyURL: draft.copyURL, kind: draft.asset.kind,
                downscales4KTo1080p: draft.downscales4KTo1080p,
                photoDownscalesTo12MP: draft.photoDownscalesTo12MP,
                expectedDuration: draft.trimRange?.duration
            )
        }
        guard verification.passed else {
            Self.cleanup(draft.stagingDirectory)
            let notSmaller = verification.failures.contains { $0.isNotSmaller }
            return .kept(recordKept(
                asset: draft.asset, preset: draft.preset,
                estimatedSavingsBytes: draft.estimatedSavingsBytes,
                sourceBytes: draft.sourceBytes,
                reason: localized("Verification failed: %@", verification.readableReason),
                keptFailure: notSmaller ? .notSmaller : nil
            ))
        }
        let copyBytes = verification.copy?.byteSize ?? 0
        return .prepared(PreparedItem(
            id: draft.id,
            asset: draft.asset,
            metadata: draft.metadata,
            original: draft.original,
            copyURL: draft.copyURL,
            copyTypeIdentifier: draft.copyTypeIdentifier,
            sourceBytes: draft.sourceBytes,
            copyBytes: copyBytes,
            originalFacts: verification.original,
            copyFacts: verification.copy,
            estimatedSavingsBytes: draft.estimatedSavingsBytes,
            preset: draft.preset,
            photoFormat: draft.photoFormat,
            stagingDirectory: draft.stagingDirectory,
            outputKind: draft.outputKind,
            livePhotoAction: draft.livePhotoAction,
            livePhotoStillFrameTime: draft.livePhotoStillFrameTime,
            copyMotionURL: draft.copyMotionURL,
            trimRange: draft.trimRange
        ))
    }

    // MARK: - Replace

    public func replace(prepared: PreparedItem) async -> ItemRunResult {
        let asset = prepared.asset
        let preset = prepared.preset
        let estimated = prepared.estimatedSavingsBytes
        let sourceBytes = prepared.sourceBytes
        let metadata = prepared.metadata

        let outputKind = prepared.resolvedOutputKind
        let context = ReplacementContext(
            original: asset, metadata: metadata, copyURL: prepared.copyURL,
            copyTypeIdentifier: prepared.copyTypeIdentifier, kind: outputKind,
            copyPairedVideoURL: prepared.copyMotionURL,
            copyPairedVideoTypeIdentifier: prepared.copyMotionURL == nil ? nil : "com.apple.quicktime-movie"
        )
        let copyIdentifier: String
        do {
            copyIdentifier = try await services.photos.createCopy(context)
        } catch {
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("Couldn't save the copy. %@", Self.describe(error))
            )
        }

        let outputKindMatches = await services.photos.verifyOutputKind(
            identifier: copyIdentifier, kind: outputKind
        )
        if !outputKindMatches {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            let reason = outputKind == .livePhoto
                ? localized("Photos didn't keep the copy as a Live Photo.")
                : localized("The copy didn't have the expected media type.")
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes, reason: reason
            )
        }

        let metadataIssues: [MetadataIssue]
        do {
            metadataIssues = try await services.photos.verifyCopy(identifier: copyIdentifier, matches: metadata)
        } catch {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("Couldn't confirm the copy's details. %@", Self.describe(error))
            )
        }
        if let issue = metadataIssues.first {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("The copy didn't keep all its details: %@.", issue.readableReason)
            )
        }

        let confirmation = await services.photos.confirmCopyStored(
            originalIdentifier: asset.localIdentifier, copyIdentifier: copyIdentifier
        )
        if case .unconfirmed(let message) = confirmation {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: message.isEmpty ? localized("The copy isn't confirmed in iCloud yet.") : message
            )
        }

        let liveState = await services.photos.originalLiveState(identifier: asset.localIdentifier)
        guard let liveState, liveState.exists else {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("The original is no longer in the library.")
            )
        }
        guard liveState.matches(metadata) else {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("The original changed while it was being compressed.")
            )
        }

        // Keep a copy of the original before anything is removed, so this
        // replacement can be undone later. Live Photos keep both files so
        // undo restores the pair.
        let recordID = UUID().uuidString
        let backupURL: URL
        let backupMotionURL: URL?
        do {
            if let motionURL = prepared.original.pairedVideoURL {
                let backup = try services.backupStore.storePair(
                    originalURL: prepared.original.url,
                    pairedVideoURL: motionURL,
                    recordID: recordID,
                    fileExtension: prepared.original.url.pathExtension
                )
                backupURL = backup.originalURL
                backupMotionURL = backup.pairedVideoURL
            } else {
                backupURL = try services.backupStore.store(
                    originalURL: prepared.original.url,
                    recordID: recordID,
                    fileExtension: prepared.original.url.pathExtension
                )
                backupMotionURL = nil
            }
        } catch {
            await services.photos.discardCopy(identifier: copyIdentifier)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("Couldn't save the original for undo. %@", Self.describe(error))
            )
        }

        do {
            let outcome = try await services.photos.deleteOriginals([asset.localIdentifier])
            guard outcome.deleted.contains(asset.localIdentifier) else {
                await services.photos.discardCopy(identifier: copyIdentifier)
                services.backupStore.remove(backupPath: backupURL.path)
                Self.cleanup(prepared.stagingDirectory)
                let detail = outcome.failed[asset.localIdentifier] ?? localized("It wasn't removed.")
                return recordKept(
                    asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                    sourceBytes: sourceBytes,
                    reason: localized("Couldn't remove the original. %@", detail)
                )
            }
        } catch {
            await services.photos.discardCopy(identifier: copyIdentifier)
            services.backupStore.remove(backupPath: backupURL.path)
            Self.cleanup(prepared.stagingDirectory)
            return recordKept(
                asset: asset, preset: preset, estimatedSavingsBytes: estimated,
                sourceBytes: sourceBytes,
                reason: localized("Couldn't remove the original. %@", Self.describe(error))
            )
        }

        Self.cleanup(prepared.stagingDirectory)
        let undo = HistoryUndo(
            backupPath: backupURL.path,
            metadata: metadata,
            originalKind: asset.kind.rawValue,
            backupMotionPath: backupMotionURL?.path
        )
        return record(
            asset: asset, preset: preset, estimatedSavingsBytes: estimated,
            sourceBytes: sourceBytes, resultBytes: prepared.copyBytes,
            outcome: .replaced, copyIdentifier: copyIdentifier, reason: nil,
            recordID: recordID, undo: undo
        )
    }

    /// The user chose not to replace. The staged copy is discarded and the
    /// original is untouched.
    public func keep(prepared: PreparedItem) -> ItemRunResult {
        Self.cleanup(prepared.stagingDirectory)
        return recordKept(
            asset: prepared.asset, preset: prepared.preset,
            estimatedSavingsBytes: prepared.estimatedSavingsBytes,
            sourceBytes: prepared.sourceBytes,
            reason: localized("Kept after preview.")
        )
    }

    /// The user kept an original that was never encoded. Logged immediately;
    /// nothing is staged or removed.
    public func keepOriginal(asset: AssetSnapshot, preset: Preset) -> ItemRunResult {
        recordKept(
            asset: asset, preset: preset, estimatedSavingsBytes: 0,
            sourceBytes: asset.knownByteSize ?? 0,
            reason: localized("Kept.")
        )
    }

    /// Prepare then replace immediately, without a review step. Used by tests
    /// and pipeline callers; the interactive flow marks Replace, then commits.
    public func process(
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        photoFormat: PhotoOutputFormat,
        estimatedSavingsBytes: Int64,
        stagingDirectory: URL,
        livePhotoPlan: LivePhotoPlan? = nil
    ) async -> ItemRunResult {
        switch await prepare(
            asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
            estimatedSavingsBytes: estimatedSavingsBytes, stagingDirectory: stagingDirectory,
            livePhotoPlan: livePhotoPlan
        ) {
        case .prepared(let item):
            return await replace(prepared: item)
        case .kept(let result):
            return result
        }
    }

    // MARK: - History

    private func recordKept(
        asset: AssetSnapshot, preset: Preset, estimatedSavingsBytes: Int64,
        sourceBytes: Int64, reason: String, keptFailure: KeptFailure? = nil
    ) -> ItemRunResult {
        record(
            asset: asset, preset: preset, estimatedSavingsBytes: estimatedSavingsBytes,
            sourceBytes: sourceBytes, resultBytes: sourceBytes,
            outcome: .kept, copyIdentifier: nil, reason: reason,
            recordID: nil, undo: nil, keptFailure: keptFailure
        )
    }

    private func record(
        asset: AssetSnapshot, preset: Preset, estimatedSavingsBytes: Int64,
        sourceBytes: Int64, resultBytes: Int64,
        outcome: HistoryOutcome, copyIdentifier: String?, reason: String?,
        recordID: String?, undo: HistoryUndo?,
        keptFailure: KeptFailure? = nil
    ) -> ItemRunResult {
        let entry = HistoryEntry(
            recordID: recordID,
            assetIdentifier: asset.localIdentifier,
            kind: asset.kind.rawValue,
            preset: preset.rawValue,
            sourceBytes: sourceBytes,
            resultBytes: resultBytes,
            outcome: outcome,
            reason: reason,
            copyIdentifier: copyIdentifier,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.duration,
            creationDate: asset.creationDate,
            undo: undo,
            sourceWasFolder: services.sourceIsFolder ? true : nil
        )
        var warning: String?
        do {
            try services.history.append(entry)
        } catch {
            warning = localized("History wasn't saved: %@", error.localizedDescription)
        }

        let resultOutcome: ItemRunResult.Outcome
        switch outcome {
        case .replaced:
            resultOutcome = .replaced(copyIdentifier: copyIdentifier ?? "", copyBytes: resultBytes)
        case .kept, .undone, .deleted:
            resultOutcome = .kept(reason: reason ?? localized("Kept"))
        }
        return ItemRunResult(
            id: asset.localIdentifier,
            asset: asset,
            estimatedSavingsBytes: estimatedSavingsBytes,
            sourceBytes: sourceBytes,
            outcome: resultOutcome,
            historyWarning: warning,
            failure: keptFailure
        )
    }

    private static func cleanup(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func describe(_ error: Error) -> String {
        if let replacement = error as? ReplacementError { return replacement.readableReason }
        return error.localizedDescription
    }
}
