import Foundation
import Testing
@testable import ShrinkersCore

private struct PipelineFixture {
    let root: URL
    let staging: URL
    let history: HistoryLog
    let spy: ReplacementSpy
    let pipeline: ReplacementPipeline

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-pipeline-\(UUID().uuidString)", isDirectory: true)
        staging = root.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let services = spy.makeServices(history: history, stagingRoot: staging)
        pipeline = ReplacementPipeline(services: services)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    func entries() -> [HistoryEntry] {
        (try? history.entries()) ?? []
    }
}

private func videoAsset(size: Int64 = 200_000_000, edited: Bool = false) -> AssetSnapshot {
    AssetSnapshot(
        localIdentifier: "video-1",
        creationDate: Date(timeIntervalSince1970: 1_700_000_000),
        pixelWidth: 3840, pixelHeight: 2160,
        isVideo: true, duration: 60,
        hasAdjustments: edited,
        byteSize: size,
        modificationDate: Date(timeIntervalSince1970: 1_700_000_100)
    )
}

private func photoAsset(size: Int64 = 12_000_000) -> AssetSnapshot {
    AssetSnapshot(
        localIdentifier: "photo-1",
        creationDate: Date(timeIntervalSince1970: 1_700_000_000),
        pixelWidth: 4032, pixelHeight: 3024,
        byteSize: size,
        modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
        uniformTypeIdentifier: "public.heic"
    )
}

@Suite struct ReplacementPipelineTests {
    private func run(
        _ fixture: PipelineFixture,
        asset: AssetSnapshot = videoAsset(),
        preset: Preset = .balanced,
        photoFormat: PhotoOutputFormat = .heic
    ) async -> ItemRunResult {
        await fixture.pipeline.process(
            asset: asset,
            preset: preset,
            photoFormat: photoFormat,
            estimatedSavingsBytes: 146_000_000,
            stagingDirectory: fixture.staging
        )
    }

    @Test func happyPathReplacesAndRecordsHistory() async throws {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }

        let result = await run(fixture)

        #expect(result.isReplaced)
        #expect(result.sourceBytes == 200_000_000)
        #expect(result.copyBytes == 20_000_000)
        #expect(result.savedBytes == 180_000_000)
        #expect(result.historyWarning == nil)
        #expect(result.keptReason == nil)

        #expect(fixture.spy.exportCallCount == 1)
        #expect(fixture.spy.compressCallCount == 1)
        #expect(fixture.spy.verifierCallCount == 1)
        #expect(fixture.spy.createdContexts.count == 1)
        #expect(fixture.spy.verifiedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.discardedCopyIdentifiers.isEmpty)
        #expect(fixture.spy.deletedIdentifierBatches == [["video-1"]])

        let context = try #require(fixture.spy.createdContexts.first)
        #expect(context.kind == .video)
        #expect(context.copyTypeIdentifier == "com.apple.quicktime-movie")
        #expect(context.copyURL.pathExtension == "mov")
        #expect(context.original.localIdentifier == "video-1")

        let entries = fixture.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .replaced)
        #expect(entries.first?.sourceBytes == 200_000_000)
        #expect(entries.first?.resultBytes == 20_000_000)
        #expect(entries.first?.assetIdentifier == "video-1")
        #expect(entries.first?.preset == "balanced")

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path)
        #expect(leftovers.isEmpty)
    }

    @Test func photoFormatsChooseExtensionAndType() async throws {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }

        _ = await run(fixture, asset: photoAsset(), photoFormat: .jpeg)
        #expect(fixture.spy.createdContexts.last?.copyTypeIdentifier == "public.jpeg")
        #expect(fixture.spy.createdContexts.last?.copyURL.pathExtension == "jpg")

        fixture.spy.exportUTI = "public.heic"
        _ = await run(fixture, asset: photoAsset(), photoFormat: .matchOriginal)
        #expect(fixture.spy.createdContexts.last?.copyTypeIdentifier == "public.heic")
        #expect(fixture.spy.createdContexts.last?.copyURL.pathExtension == "heic")

        fixture.spy.exportUTI = "public.png"
        _ = await run(fixture, asset: photoAsset(), photoFormat: .matchOriginal)
        #expect(fixture.spy.createdContexts.last?.copyTypeIdentifier == "public.jpeg")
        #expect(fixture.spy.createdContexts.last?.copyURL.pathExtension == "jpg")
    }

    @Test func metadataFailureKeepsOriginalBeforeExport() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.metadataError = ReplacementError.metadataUnreadable("Photos scripting was denied.")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't read the original's metadata") == true)
        #expect(result.keptReason?.contains("Photos scripting was denied.") == true)
        #expect(result.savedBytes == 0)
        #expect(fixture.spy.exportCallCount == 0)
        #expect(fixture.spy.createdContexts.isEmpty)
        #expect(fixture.entries().count == 1)
        #expect(fixture.entries().first?.outcome == .kept)
        #expect(fixture.entries().first?.reason?.contains("metadata") == true)
    }

    @Test func exportFailureKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.exportError = SpyError("iCloud download failed")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't read the original") == true)
        #expect(fixture.spy.compressCallCount == 0)
        #expect(fixture.spy.createdContexts.isEmpty)
        #expect(fixture.entries().first?.outcome == .kept)
    }

    @Test func compressionFailureKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.compressError = ReplacementError.compressFailed("encoder unavailable")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't compress the file") == true)
        #expect(fixture.spy.verifierCallCount == 0)
        #expect(fixture.spy.createdContexts.isEmpty)
    }

    @Test func verificationFailureKeepsOriginalAndNeverImports() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.verificationFailures = [.notSmaller(originalBytes: 200_000_000, copyBytes: 210_000_000)]
        fixture.spy.verificationCopyBytes = 210_000_000

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Verification failed") == true)
        #expect(result.keptReason?.contains("isn't smaller") == true)
        #expect(result.failure == .notSmaller)
        #expect(fixture.spy.createdContexts.isEmpty)
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func rejectedCopyKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.createCopyError = ReplacementError.copyRejected("library busy")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't save the copy") == true)
        #expect(fixture.spy.discardedCopyIdentifiers.isEmpty)
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func copyMetadataMismatchDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.metadataIssues = [.albumMissing("Trip")]

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("didn't keep all its details") == true)
        #expect(result.keptReason?.contains("Trip") == true)
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
        #expect(fixture.entries().first?.outcome == .kept)
    }

    @Test func copyVerificationErrorDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.verifyCopyError = SpyError("readback failed")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't confirm the copy's details") == true)
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func unconfirmedCloudCopyDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.cloudConfirmation = .unconfirmed("The copy is still waiting to sync to iCloud.")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason == "The copy is still waiting to sync to iCloud.")
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func cloudConfirmationNotNeededAlsoPasses() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.cloudConfirmation = .notNeeded

        let result = await run(fixture)

        #expect(result.isReplaced)
        #expect(fixture.spy.discardedCopyIdentifiers.isEmpty)
    }

    @Test func missingOriginalBeforeDeleteDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.liveStateOverride = LiveOriginalState(exists: false)

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason == "The original is no longer in the library.")
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func changedOriginalBeforeDeleteDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        var changed = LiveOriginalState(
            exists: true,
            modificationDate: Date(timeIntervalSince1970: 1_800_000_000),
            isFavorite: false,
            hasAdjustments: false,
            isHidden: false
        )
        changed.isFavorite = true
        fixture.spy.liveStateOverride = changed

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason == "The original changed while it was being compressed.")
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func deleteRefusalDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.deleteOutcome = DeletionOutcome(deleted: [], failed: ["video-1": "Photos refused"])

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't remove the original") == true)
        #expect(result.keptReason?.contains("Photos refused") == true)
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
    }

    @Test func deleteErrorDiscardsCopyAndKeepsOriginal() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.deleteError = SpyError("permission denied")

        let result = await run(fixture)

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't remove the original") == true)
        #expect(result.keptReason?.contains("permission denied") == true)
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
    }

    @Test func historyFailureStillReportsReplacedWithWarning() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-pipeline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        // A directory at the history path makes both read and write fail.
        let brokenHistoryURL = root.appendingPathComponent("History.json", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenHistoryURL, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: brokenHistoryURL.appendingPathComponent("occupied"))

        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let services = spy.makeServices(history: HistoryLog(fileURL: brokenHistoryURL), stagingRoot: staging)
        let pipeline = ReplacementPipeline(services: services)

        let result = await pipeline.process(
            asset: videoAsset(), preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 146_000_000, stagingDirectory: staging
        )

        #expect(result.isReplaced)
        #expect(result.historyWarning?.contains("History wasn't saved") == true)
        #expect(spy.deletedIdentifierBatches == [["video-1"]])
    }

    @Test func exportedByteSizeBeatsReportedAssetSize() async {
        let fixture = PipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.exportByteSize = 250_000_000

        let result = await run(fixture, asset: videoAsset(size: 200_000_000))

        #expect(result.sourceBytes == 250_000_000)
        #expect(result.savedBytes == 230_000_000)
        #expect(fixture.entries().first?.sourceBytes == 250_000_000)
    }
}

@MainActor
@Suite struct ShrinkersFlowCommitTests {
    private struct GrantedAccess: LibraryAccess {
        func currentStatus() async -> LibraryAccessStatus { .granted }
        func requestAccess() async -> LibraryAccessStatus { .granted }
    }

    private final class FixedLoader: LibraryLoader, @unchecked Sendable {
        var assets: [AssetSnapshot]
        init(_ assets: [AssetSnapshot]) { self.assets = assets }
        func loadAll() async throws -> [AssetSnapshot] { assets }
    }

    private func makeFlow(
        assets: [AssetSnapshot],
        spy: ReplacementSpy? = nil,
        sessionStore: ReviewSessionStore? = nil
    ) -> (ShrinkersFlow, ReplacementSpy, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-flow-\(UUID().uuidString)", isDirectory: true)
        let spy = spy ?? ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(history: history, stagingRoot: root.appendingPathComponent("Staging", isDirectory: true))
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader(assets),
            services: services,
            sessionStore: sessionStore
        )
        return (flow, spy, root)
    }

    private func largeVideo(_ id: String = "video-1", size: Int64 = 200_000_000, edited: Bool = false) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 60,
            hasAdjustments: edited, byteSize: size,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    private func bigPhoto(_ id: String = "photo-1", size: Int64 = 80_000_000) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_699_000_000),
            pixelWidth: 4032, pixelHeight: 3024, byteSize: size,
            modificationDate: Date(timeIntervalSince1970: 1_699_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    @Test func commitReplacesMarkedItemsAndWritesHistory() async throws {
        let (flow, spy, root) = makeFlow(assets: [largeVideo(), bigPhoto()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        #expect(flow.phase == .report)
        #expect(flow.walkAssets.map(\.localIdentifier) == ["video-1", "photo-1"])

        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.focusedAsset?.localIdentifier == "photo-1")
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.markedReplacementCount == 2)
        #expect(flow.markedReplacementSavedBytes == 240_000_000)
        // Nothing replaces until the commit.
        #expect(spy.createdContexts.isEmpty)
        #expect(spy.deletedIdentifierBatches.isEmpty)
        #expect(flow.historyEntries.isEmpty)

        await flow.requestCommit()

        #expect(flow.phase == .report)
        #expect(flow.lastCommit?.replacedCount == 2)
        #expect(flow.lastCommit?.failedCount == 0)
        #expect(flow.lastCommit?.freedBytes == 240_000_000)
        #expect(spy.deletedIdentifierBatches == [["video-1"], ["photo-1"]])
        #expect(flow.historyEntries.count == 2)
        #expect(flow.historyTotals.replacedCount == 2)
        #expect(flow.historyTotals.savedBytes == 240_000_000)
        #expect(flow.report?.assets.map(\.localIdentifier) == ["copy-1", "copy-2"])

        flow.showHistory()
        #expect(flow.historyPresented)
        #expect(flow.historyLoadError == nil)
        flow.dismissHistory()
        #expect(!flow.historyPresented)
    }

    @Test func editedItemsRequireDisclosureBeforeTheCommit() async throws {
        let (flow, spy, root) = makeFlow(assets: [largeVideo(edited: true)])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.markedEditedCount == 1)

        await flow.requestCommit()

        #expect(flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(flow.run == nil)
        #expect(spy.createdContexts.isEmpty)

        flow.cancelEditedDisclosure()
        #expect(!flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(spy.createdContexts.isEmpty)

        await flow.requestCommit()
        #expect(flow.editedDisclosurePresented)
        await flow.confirmEditedDisclosureAndCommit()

        #expect(!flow.editedDisclosurePresented)
        #expect(flow.lastCommit?.replacedCount == 1)
        #expect(spy.deletedIdentifierBatches == [["video-1"]])
    }

    @Test func failedCompressionKeepsOriginalAndOthersStillCompress() async throws {
        let (flow, spy, root) = makeFlow(assets: [largeVideo(), bigPhoto()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        spy.verificationFailures = [.notSmaller(originalBytes: 1, copyBytes: 2)]

        await flow.compressFocused()

        #expect(flow.focusedPreview == nil)
        #expect(flow.focusedPreviewFailure?.contains("Verification failed") == true)
        #expect(flow.historyEntries.count == 1)
        #expect(flow.historyEntries.first?.outcome == .kept)
        #expect(spy.createdContexts.isEmpty)

        spy.verificationFailures = []
        flow.focusNext()
        #expect(flow.focusedAsset?.localIdentifier == "photo-1")
        await flow.compressFocused()
        #expect(flow.focusedPreview != nil)
        flow.markFocusedForReplacement()
        await flow.requestCommit()

        #expect(spy.deletedIdentifierBatches == [["photo-1"]])
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "video-1" }) == true)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "copy-1" }) == true)
    }

    @Test func livePhotosEnterTheWalkAndUnknownSizesDoNot() async throws {
        let live = AssetSnapshot(
            localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024,
            isLivePhoto: true, byteSize: 300_000_000
        )
        let unknown = AssetSnapshot(localIdentifier: "unknown", pixelWidth: 4032, pixelHeight: 3024)
        let (flow, _, root) = makeFlow(assets: [largeVideo(), live, unknown])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()

        #expect(flow.walkAssets.map(\.localIdentifier) == ["live", "video-1"])
        #expect(flow.isWalkMember(live))
        #expect(!flow.isWalkMember(unknown))
        #expect(!flow.canCompressFocused, "a Live Photo needs a chosen variant first")
    }

    @Test func rescanClearsMarksAndStagedCopies() async throws {
        let (flow, spy, root) = makeFlow(assets: [largeVideo()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.markedReplacementCount == 1)

        await flow.rescan()

        #expect(flow.phase == .report)
        #expect(flow.run == nil)
        #expect(flow.replaceMarks.isEmpty)
        #expect(flow.focusedPreview == nil)
        #expect(spy.createdContexts.isEmpty)
    }
}
