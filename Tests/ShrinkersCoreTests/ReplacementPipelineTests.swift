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
@Suite struct ShrinkersFlowQueueTests {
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

    @Test func editedItemsRequireDisclosureBeforeQueueStarts() async {
        let (flow, spy, root) = makeFlow(assets: [largeVideo(edited: true)])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        flow.selectAll()
        #expect(flow.editedSelectedCount == 1)

        await flow.startQueue()

        #expect(flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(flow.run == nil)
        #expect(spy.exportCallCount == 0)

        flow.cancelEditedDisclosure()
        #expect(!flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(spy.exportCallCount == 0)

        await flow.startQueue()
        #expect(flow.editedDisclosurePresented)
        await flow.confirmEditedDisclosureAndStart()

        #expect(!flow.editedDisclosurePresented)
        #expect(flow.phase == .preview)
        #expect(flow.previewQueue.count == 1)
        #expect(flow.run == nil)
        #expect(spy.exportCallCount == 1)
        #expect(spy.createdContexts.isEmpty)

        await flow.approvePreviewCurrent()

        #expect(flow.phase == .summary)
        #expect(flow.run?.summary?.replacedCount == 1)
    }

    @Test func queueRunsSelectedItemsAndWritesHistory() async {
        let (flow, spy, root) = makeFlow(assets: [largeVideo(), bigPhoto()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        #expect(flow.phase == .report)
        #expect(flow.selectedIdentifiers.isEmpty)
        #expect(flow.editedSelectedCount == 0)
        flow.selectAll()

        await flow.startQueue()

        // Multi-step by default: preparation never touches Photos.
        #expect(flow.phase == .preview)
        #expect(flow.previewQueue.count == 2)
        #expect(flow.previewCurrent?.id == "video-1")
        #expect(flow.previewRemainingCount == 2)
        #expect(spy.exportCallCount == 2)
        #expect(spy.createdContexts.isEmpty)
        #expect(spy.deletedIdentifierBatches.isEmpty)
        #expect(flow.run == nil)

        await flow.approvePreviewCurrent()
        #expect(flow.phase == .preview)
        #expect(flow.previewCurrent?.id == "photo-1")
        #expect(spy.createdContexts.count == 1)
        #expect(spy.deletedIdentifierBatches == [["video-1"]])
        #expect(flow.previewRemainingCount == 1)

        await flow.approvePreviewCurrent()

        #expect(flow.phase == .summary)
        let summary = flow.run?.summary
        #expect(summary?.plannedCount == 2)
        #expect(summary?.replacedCount == 2)
        #expect(summary?.keptCount == 0)
        #expect(summary?.stoppedEarly == false)
        #expect(summary?.savedBytes == 240_000_000)
        #expect(spy.exportCallCount == 2)
        #expect(spy.deletedIdentifierBatches.count == 2)

        flow.showHistory()
        #expect(flow.historyPresented)
        #expect(flow.historyEntries.count == 2)
        #expect(flow.historyTotals.replacedCount == 2)
        #expect(flow.historyTotals.savedBytes == 240_000_000)
        #expect(flow.historyLoadError == nil)
        flow.dismissHistory()
        #expect(!flow.historyPresented)
    }

    @Test func failedItemKeepsOriginalAndOthersContinue() async {
        let (flow, spy, root) = makeFlow(assets: [largeVideo(), bigPhoto()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        flow.selectAll()
        // Fail verification only for the first compression.
        spy.verificationFailures = [.notSmaller(originalBytes: 1, copyBytes: 2)]

        await flow.startQueue()

        let results = flow.run?.summary?.results ?? []
        #expect(results.count == 2)
        #expect(results.allSatisfy { !$0.isReplaced })
        #expect(results.allSatisfy { $0.keptReason?.contains("Verification failed") == true })
        #expect(flow.run?.summary?.replacedCount == 0)
        #expect(flow.run?.summary?.keptCount == 2)
        #expect(flow.historyEntries.count == 2)
        #expect(flow.historyEntries.allSatisfy { $0.outcome == .kept })
    }

    @Test func stopQueueFinishesCurrentItemOnly() async {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 150_000_000
        let (flow, _, root) = makeFlow(assets: [largeVideo("v1"), bigPhoto("p1")], spy: spy)
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        flow.selectAll()

        let task = Task { await flow.startQueue() }
        while spy.compressCallCount == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        flow.stopQueue()
        #expect(flow.isStopping)
        await task.value

        #expect(flow.phase == .preview)
        #expect(flow.previewQueue.count == 1)
        #expect(spy.exportCallCount == 1)
        #expect(spy.createdContexts.isEmpty)

        await flow.approvePreviewCurrent()

        #expect(flow.phase == .summary)
        #expect(flow.run?.summary?.stoppedEarly == true)
        #expect(flow.run?.summary?.plannedCount == 2)
        #expect(flow.run?.summary?.results.count == 1)
        #expect(flow.run?.summary?.replacedCount == 1)
    }

    @Test func decisionsOverrideAutoSelection() async {
        let (flow, _, root) = makeFlow(assets: [largeVideo(), bigPhoto()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()

        #expect(flow.selectedIdentifiers.isEmpty)
        let video = flow.report!.assets.first { $0.localIdentifier == "video-1" }!
        let photo = flow.report!.assets.first { $0.localIdentifier == "photo-1" }!

        flow.toggleDecision(for: video)
        #expect(flow.decisions["video-1"] == .compress)
        #expect(flow.selectedIdentifiers == ["video-1"])

        flow.toggleDecision(for: photo)
        #expect(flow.decisions["photo-1"] == .compress)
        #expect(Set(flow.selectedIdentifiers) == ["video-1", "photo-1"])

        flow.toggleDecision(for: video)
        #expect(flow.decisions["video-1"] == .keep)
        #expect(flow.selectedIdentifiers == ["photo-1"])

        // Explicit decisions are independent of the optional threshold.
        flow.threshold = 500_000_000
        #expect(flow.selectedIdentifiers == ["photo-1"])

        flow.toggleDecision(for: photo)
        #expect(flow.decisions["photo-1"] == .keep)
        #expect(flow.selectedIdentifiers.isEmpty)
    }

    @Test func livePhotosAndUnknownSizesCannotBeSelected() async {
        let live = AssetSnapshot(
            localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024,
            isLivePhoto: true, byteSize: 300_000_000
        )
        let unknown = AssetSnapshot(localIdentifier: "unknown", pixelWidth: 4032, pixelHeight: 3024)
        let (flow, _, root) = makeFlow(assets: [largeVideo(), live, unknown])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()

        #expect(flow.selectedIdentifiers.isEmpty)
        flow.selectAll()
        #expect(flow.selectedIdentifiers == ["video-1"])
        for asset in [live, unknown] {
            #expect(!flow.isSelectable(asset))
            flow.setDecision(.compress, for: asset)
            #expect(!flow.isSelected(asset))
            flow.toggleDecision(for: asset)
            #expect(flow.decisions[asset.localIdentifier] == nil)
        }
    }

    @Test func decisionsPersistAndResumeForSameLibrary() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ReviewSessionStore(fileURL: dir.appendingPathComponent("ReviewSession.json"))
        let v1 = largeVideo("v1")
        let p1 = bigPhoto("p1")
        let p2 = AssetSnapshot(
            localIdentifier: "p2", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 60_000_000, modificationDate: Date(timeIntervalSince1970: 1_699_000_000)
        )
        let assets = [v1, p1, p2]

        let (first, _, root1) = makeFlow(assets: assets, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: root1) }
        await first.requestAccessThenScan()
        #expect(first.focusedAsset?.localIdentifier == "v1")
        first.setDecision(.compress, for: v1)
        first.setDecision(.keep, for: p1)
        first.setDecision(.keep, for: p2)
        #expect(first.decisions == ["v1": .compress, "p1": .keep, "p2": .keep])

        let (second, _, root2) = makeFlow(assets: assets, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: root2) }
        await second.requestAccessThenScan()
        #expect(second.decisions == ["v1": .compress, "p1": .keep, "p2": .keep])

        // Same IDs but a changed size invalidates the saved decisions.
        var changed = assets
        changed[0].byteSize = 100_000_000
        let (third, _, root3) = makeFlow(assets: changed, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: root3) }
        await third.requestAccessThenScan()
        #expect(third.decisions.isEmpty)
    }

    @Test func rescanAfterSummaryClearsRunAndDecisions() async {
        let (flow, _, root) = makeFlow(assets: [largeVideo()])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        flow.selectAll()
        await flow.startQueue()
        #expect(flow.phase == .preview)
        await flow.approvePreviewCurrent()
        #expect(flow.phase == .summary)
        flow.setDecision(.keep, for: largeVideo())

        await flow.rescan()

        #expect(flow.phase == .report)
        #expect(flow.run == nil)
        #expect(flow.decisions.isEmpty)
        #expect(flow.selectedIdentifiers.isEmpty)
    }
}
