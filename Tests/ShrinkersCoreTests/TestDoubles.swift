import Foundation
@testable import ShrinkersCore

struct SpyError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String = "boom") { self.message = message }
}

/// One configurable stand-in for every replacement seam. All mutable state
/// is guarded because the pipeline calls the seams from async contexts.
final class ReplacementSpy: @unchecked Sendable {
    private let lock = NSLock()

    // Configurable behaviour
    var metadataOverride: ItemMetadata?
    var metadataError: Error?
    var exportError: Error?
    var exportByteSize: Int64?
    var exportUTI: String? = "public.heic"
    var compressError: Error?
    var compressDelayNanoseconds: UInt64 = 0
    private var activeCompressions = 0
    private(set) var maxActiveCompressions = 0
    var verificationFailures: [VerificationFailure] = []
    var verificationCopyBytes: Int64 = 0
    var createCopyError: Error?
    var metadataIssues: [MetadataIssue] = []
    var verifyCopyError: Error?
    var cloudConfirmation: CloudConfirmation = .confirmed
    var liveStateOverride: LiveOriginalState?
    var deleteOutcome: DeletionOutcome?
    var deleteError: Error?
    var deleteDelayNanoseconds: UInt64 = 0
    var verifyOutputKindResult = true

    // Recorded calls
    private(set) var exportCallCount = 0
    private(set) var compressCallCount = 0
    private(set) var verifierCallCount = 0
    private(set) var liveCompressPlans: [LivePhotoPlan] = []
    private(set) var liveVerifyPlans: [LivePhotoPlan] = []
    private(set) var verifyDownscaleFlags: [Bool] = []
    private(set) var createdContexts: [ReplacementContext] = []
    private(set) var verifiedCopyIdentifiers: [String] = []
    private(set) var discardedCopyIdentifiers: [String] = []
    private(set) var deletedIdentifierBatches: [[String]] = []
    private(set) var capturedMetadata: [ItemMetadata] = []
    private(set) var metadataByIdentifier: [String: ItemMetadata] = [:]

    func incrementExport() {
        lock.lock(); defer { lock.unlock() }
        exportCallCount += 1
    }

    func recordCompression() {
        lock.lock(); defer { lock.unlock() }
        compressCallCount += 1
    }

    private(set) var compressTrimRanges: [TrimRange?] = []

    func recordCompression(trimRange: TrimRange?) {
        lock.lock(); defer { lock.unlock() }
        compressCallCount += 1
        compressTrimRanges.append(trimRange)
    }

    func beginCompression() {
        lock.lock(); defer { lock.unlock() }
        activeCompressions += 1
        maxActiveCompressions = max(maxActiveCompressions, activeCompressions)
    }

    func endCompression() {
        lock.lock(); defer { lock.unlock() }
        activeCompressions -= 1
    }

    func recordLiveCompression(_ plan: LivePhotoPlan) {
        lock.lock(); defer { lock.unlock() }
        liveCompressPlans.append(plan)
    }

    func recordLiveVerification(_ plan: LivePhotoPlan) {
        lock.lock(); defer { lock.unlock() }
        liveVerifyPlans.append(plan)
    }

    func recordVerifyDownscale(_ flag: Bool) {
        lock.lock(); defer { lock.unlock() }
        verifyDownscaleFlags.append(flag)
    }

    private(set) var verifyExpectedDurations: [TimeInterval?] = []

    func recordVerifyExpectedDuration(_ duration: TimeInterval?) {
        lock.lock(); defer { lock.unlock() }
        verifyExpectedDurations.append(duration)
    }

    func recordVerifierCall() {
        lock.lock(); defer { lock.unlock() }
        verifierCallCount += 1
    }

    func recordContext(_ context: ReplacementContext) {
        lock.lock(); defer { lock.unlock() }
        createdContexts.append(context)
    }

    func recordVerifiedCopy(_ identifier: String) {
        lock.lock(); defer { lock.unlock() }
        verifiedCopyIdentifiers.append(identifier)
    }

    func recordDiscard(_ identifier: String) {
        lock.lock(); defer { lock.unlock() }
        discardedCopyIdentifiers.append(identifier)
    }

    func recordDeletion(_ identifiers: [String]) {
        lock.lock(); defer { lock.unlock() }
        deletedIdentifierBatches.append(identifiers)
    }

    func recordMetadata(_ metadata: ItemMetadata, identifier: String) {
        lock.lock(); defer { lock.unlock() }
        capturedMetadata.append(metadata)
        metadataByIdentifier[identifier] = metadata
    }

    func metadata(forIdentifier identifier: String) -> ItemMetadata? {
        lock.lock(); defer { lock.unlock() }
        return metadataByIdentifier[identifier] ?? capturedMetadata.last
    }

    func makeServices(
        history: HistoryLog,
        stagingRoot: URL,
        undoer: (any LibraryUndoing)? = nil,
        sourceIsFolder: Bool = false
    ) -> ReplacementServices {
        ReplacementServices(
            exporter: SpyExporter(spy: self),
            compressor: SpyCompressor(spy: self),
            verifier: SpyVerifier(spy: self),
            metadata: SpyMetadata(spy: self),
            photos: SpyPhotos(spy: self),
            history: history,
            stagingRoot: stagingRoot,
            backupStore: UndoBackupStore(
                root: stagingRoot.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
            ),
            undoer: undoer,
            sourceIsFolder: sourceIsFolder
        )
    }

    func defaultMetadata(for asset: AssetSnapshot) -> ItemMetadata {
        ItemMetadata(
            creationDate: asset.creationDate,
            location: nil,
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            hasAdjustments: asset.hasAdjustments,
            modificationDate: asset.modificationDate,
            albums: [],
            title: "",
            caption: "",
            keywords: []
        )
    }
}

private struct SpyExporter: OriginalExporting {
    let spy: ReplacementSpy

    func exportOriginal(for asset: AssetSnapshot, into directory: URL) async throws -> ExportedOriginal {
        spy.incrementExport()
        if let error = spy.exportError { throw error }
        let ext = asset.kind == .video ? "mov" : "heic"
        let url = directory.appendingPathComponent("original.\(ext)")
        let bytes = spy.exportByteSize ?? asset.knownByteSize ?? 1_000_000
        try Data(repeating: 7, count: 64).write(to: url)
        if asset.kind == .livePhoto {
            let motionURL = directory.appendingPathComponent("original-motion.mov")
            try Data(repeating: 9, count: 32).write(to: motionURL)
            return ExportedOriginal(
                url: url, kind: .livePhoto, uniformTypeIdentifier: spy.exportUTI,
                byteSize: bytes, pairedVideoURL: motionURL,
                pairedVideoTypeIdentifier: "com.apple.quicktime-movie",
                pairedVideoByteSize: 32
            )
        }
        return ExportedOriginal(url: url, kind: asset.kind, uniformTypeIdentifier: spy.exportUTI, byteSize: bytes)
    }
}

private struct SpyCompressor: MediaCompressing {
    let spy: ReplacementSpy

    func compress(original: ExportedOriginal, asset: AssetSnapshot, preset: Preset,
                  overrides: EncodingOverrides, photoFormat: PhotoOutputFormat,
                  trimRange: TrimRange?, outputURL: URL) async throws {
        spy.recordCompression(trimRange: trimRange)
        spy.beginCompression()
        defer { spy.endCompression() }
        if spy.compressDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: spy.compressDelayNanoseconds)
        }
        if let error = spy.compressError { throw error }
        try Data(repeating: 3, count: 32).write(to: outputURL)
    }

    func compressLivePhoto(
        original: ExportedOriginal, asset: AssetSnapshot, preset: Preset,
        overrides: EncodingOverrides, photoFormat: PhotoOutputFormat,
        plan: LivePhotoPlan, stillOutputURL: URL, motionOutputURL: URL?
    ) async throws {
        spy.recordCompression()
        spy.recordLiveCompression(plan)
        if let error = spy.compressError { throw error }
        try Data(repeating: 3, count: 32).write(to: stillOutputURL)
        if let motionOutputURL {
            try Data(repeating: 4, count: 24).write(to: motionOutputURL)
        }
    }
}

private struct SpyVerifier: CopyVerifying {
    let spy: ReplacementSpy

    func verify(original: ExportedOriginal, copyURL: URL, kind: MediaKind) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind, downscales4KTo1080p: false
        )
    }

    func verify(
        original: ExportedOriginal, copyURL: URL, kind: MediaKind,
        downscales4KTo1080p: Bool
    ) async -> VerificationReport {
        spy.recordVerifierCall()
        spy.recordVerifyDownscale(downscales4KTo1080p)
        let originalFact = MediaFacts(
            duration: kind == .video ? 60 : 0,
            pixelWidth: 3840,
            pixelHeight: 2160,
            byteSize: original.byteSize,
            hasAudio: false
        )
        let copyFact = MediaFacts(
            duration: kind == .video ? 60 : 0,
            pixelWidth: kind == .video && downscales4KTo1080p ? 1920 : 3840,
            pixelHeight: kind == .video && downscales4KTo1080p ? 1080 : 2160,
            byteSize: spy.verificationCopyBytes,
            hasAudio: false
        )
        return VerificationReport(failures: spy.verificationFailures, original: originalFact, copy: copyFact)
    }

    func verify(
        original: ExportedOriginal, copyURL: URL, kind: MediaKind,
        downscales4KTo1080p: Bool, photoDownscalesTo12MP: Bool,
        expectedDuration: TimeInterval?
    ) async -> VerificationReport {
        spy.recordVerifyExpectedDuration(expectedDuration)
        return await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p,
            photoDownscalesTo12MP: photoDownscalesTo12MP
        )
    }

    func verifyLivePhoto(
        original: ExportedOriginal, copyURL: URL,
        motionCopyURL: URL?, plan: LivePhotoPlan
    ) async -> VerificationReport {
        spy.recordVerifierCall()
        spy.recordLiveVerification(plan)
        let originalFact = MediaFacts(
            pixelWidth: 4032, pixelHeight: 3024, byteSize: original.byteSize
        )
        let copyFact = MediaFacts(
            pixelWidth: plan.stillFrameTime == nil ? 4032 : 1920,
            pixelHeight: plan.stillFrameTime == nil ? 3024 : 1440,
            byteSize: spy.verificationCopyBytes
        )
        return VerificationReport(
            failures: spy.verificationFailures, original: originalFact, copy: copyFact
        )
    }
}

private struct SpyMetadata: ItemMetadataProviding {
    let spy: ReplacementSpy

    func metadata(for asset: AssetSnapshot) async throws -> ItemMetadata {
        if let error = spy.metadataError { throw error }
        let metadata = spy.metadataOverride ?? spy.defaultMetadata(for: asset)
        spy.recordMetadata(metadata, identifier: asset.localIdentifier)
        return metadata
    }
}

private struct SpyPhotos: PhotosReplacing {
    let spy: ReplacementSpy

    func createCopy(_ context: ReplacementContext) async throws -> String {
        if let error = spy.createCopyError { throw error }
        spy.recordContext(context)
        return "copy-\(spy.createdContexts.count)"
    }

    func verifyCopy(identifier: String, matches metadata: ItemMetadata) async throws -> [MetadataIssue] {
        spy.recordVerifiedCopy(identifier)
        if let error = spy.verifyCopyError { throw error }
        return spy.metadataIssues
    }

    func confirmCopyStored(originalIdentifier: String, copyIdentifier: String) async -> CloudConfirmation {
        spy.cloudConfirmation
    }

    func originalLiveState(identifier: String) async -> LiveOriginalState? {
        if let override = spy.liveStateOverride { return override }
        guard let metadata = spy.metadata(forIdentifier: identifier) else { return nil }
        return LiveOriginalState(
            exists: true,
            modificationDate: metadata.modificationDate,
            isFavorite: metadata.isFavorite,
            hasAdjustments: metadata.hasAdjustments,
            isHidden: metadata.isHidden
        )
    }

    func deleteOriginals(_ identifiers: [String]) async throws -> DeletionOutcome {
        if spy.deleteDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: spy.deleteDelayNanoseconds)
        }
        spy.recordDeletion(identifiers)
        if let error = spy.deleteError { throw error }
        if let outcome = spy.deleteOutcome { return outcome }
        return DeletionOutcome(deleted: identifiers, failed: [:])
    }

    func discardCopy(identifier: String) async {
        spy.recordDiscard(identifier)
    }

    func verifyOutputKind(identifier: String, kind: MediaKind) async -> Bool {
        spy.verifyOutputKindResult
    }
}
