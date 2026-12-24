import Foundation
import Testing
@testable import ShrinkersCore

private struct LivePipelineFixture {
    let root: URL
    let staging: URL
    let history: HistoryLog
    let spy: ReplacementSpy
    let pipeline: ReplacementPipeline

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-live-pipeline-\(UUID().uuidString)", isDirectory: true)
        staging = root.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        pipeline = ReplacementPipeline(services: spy.makeServices(history: history, stagingRoot: staging))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
    func entries() -> [HistoryEntry] { (try? history.entries()) ?? [] }
}

private func liveAsset(size: Int64 = 21_000_000, edited: Bool = false) -> AssetSnapshot {
    AssetSnapshot(
        localIdentifier: "live-1",
        creationDate: Date(timeIntervalSince1970: 1_700_000_000),
        pixelWidth: 4032, pixelHeight: 3024,
        isLivePhoto: true, hasAdjustments: edited,
        byteSize: size,
        modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
        uniformTypeIdentifier: "public.heic"
    )
}

@Suite struct LivePhotoPipelineTests {
    @Test func convertToStillFromOriginalPhotoReplacesAndBacksUpMotion() async throws {
        let fixture = LivePipelineFixture()
        defer { fixture.cleanUp() }
        let asset = liveAsset()
        let plan = LivePhotoPlan(action: .convertToStill)

        let result = await fixture.pipeline.process(
            asset: asset, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 12_000_000, stagingDirectory: fixture.staging,
            livePhotoPlan: plan
        )

        #expect(result.isReplaced)
        #expect(fixture.spy.liveCompressPlans == [plan])
        #expect(fixture.spy.liveVerifyPlans == [plan])
        let context = try #require(fixture.spy.createdContexts.first)
        #expect(context.kind == .photo)
        #expect(context.copyPairedVideoURL == nil)
        #expect(fixture.spy.deletedIdentifierBatches == [["live-1"]])
        let entry = try #require(fixture.entries().first)
        #expect(entry.outcome == .replaced)
        #expect(entry.kind == "livePhoto")
        #expect(entry.undo?.originalKind == MediaKind.livePhoto.rawValue)
        let motionBackup = try #require(entry.undo?.backupMotionPath)
        #expect(FileManager.default.fileExists(atPath: motionBackup))
        #expect(fixture.spy.discardedCopyIdentifiers.isEmpty)
    }

    @Test func compressLivePhotoWithMotionFrameKeepsLivePair() async throws {
        let fixture = LivePipelineFixture()
        defer { fixture.cleanUp() }
        let plan = LivePhotoPlan(action: .compressLivePhoto, stillFrameTime: 0.8)

        let outcome = await fixture.pipeline.prepare(
            asset: liveAsset(), preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 9_000_000, stagingDirectory: fixture.staging,
            livePhotoPlan: plan
        )

        let prepared = try #require({
            if case .prepared(let item) = outcome { return item }
            return nil
        }())
        #expect(prepared.resolvedOutputKind == .livePhoto)
        #expect(prepared.livePhotoAction == .compressLivePhoto)
        #expect(prepared.livePhotoStillFrameTime == 0.8)
        let motionURL = try #require(prepared.copyMotionURL)
        #expect(FileManager.default.fileExists(atPath: motionURL.path))
        #expect(prepared.copyFacts?.pixelWidth == 1920)
        #expect(prepared.copyFacts?.pixelHeight == 1440)
        #expect(fixture.spy.liveCompressPlans == [plan])
        #expect(fixture.spy.createdContexts.isEmpty)

        let result = await fixture.pipeline.replace(prepared: prepared)
        #expect(result.isReplaced)
        let context = try #require(fixture.spy.createdContexts.first)
        #expect(context.kind == .livePhoto)
        #expect(context.copyPairedVideoURL?.path.hasSuffix("copy-motion.mov") == true)
        #expect(fixture.spy.deletedIdentifierBatches == [["live-1"]])
    }

    @Test func failedLivePairingKeepsOriginalAndDiscardsCopy() async throws {
        let fixture = LivePipelineFixture()
        defer { fixture.cleanUp() }
        fixture.spy.verifyOutputKindResult = false
        let plan = LivePhotoPlan(action: .compressLivePhoto)

        let result = await fixture.pipeline.process(
            asset: liveAsset(), preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 9_000_000, stagingDirectory: fixture.staging,
            livePhotoPlan: plan
        )

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Live Photo") == true)
        #expect(fixture.spy.createdContexts.count == 1)
        #expect(fixture.spy.discardedCopyIdentifiers == ["copy-1"])
        #expect(fixture.spy.deletedIdentifierBatches.isEmpty)
        #expect(fixture.entries().first?.outcome == .kept)
        #expect(fixture.spy.createdContexts.first?.kind == .livePhoto)
    }

    @Test func livePhotoNeedsExplicitPlan() async throws {
        let fixture = LivePipelineFixture()
        defer { fixture.cleanUp() }

        let outcome = await fixture.pipeline.prepare(
            asset: liveAsset(), preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 0, stagingDirectory: fixture.staging
        )

        guard case .kept(let result) = outcome else {
            Issue.record("Live Photo compressed without a plan")
            return
        }
        #expect(result.keptReason?.contains("Choose how") == true)
        #expect(fixture.spy.exportCallCount == 0)
    }

    @Test func editedLivePhotoIsRejectedByConverterPath() async throws {
        let fixture = LivePipelineFixture()
        defer { fixture.cleanUp() }
        let plan = LivePhotoPlan(action: .compressLivePhoto)
        let outcome = await fixture.pipeline.prepare(
            asset: liveAsset(edited: true), preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 0, stagingDirectory: fixture.staging,
            livePhotoPlan: plan
        )
        if case .prepared = outcome {
            Issue.record("Edited Live Photo should not be prepared")
        }
    }
}

@MainActor
@Suite struct LivePhotoFlowTests {
    private struct GrantedAccess: LibraryAccess {
        func currentStatus() async -> LibraryAccessStatus { .granted }
        func requestAccess() async -> LibraryAccessStatus { .granted }
    }

    private final class FixedLoader: LibraryLoader, @unchecked Sendable {
        let assets: [AssetSnapshot]
        init(_ assets: [AssetSnapshot]) { self.assets = assets }
        func loadAll() async throws -> [AssetSnapshot] { assets }
    }

    private func makeFlow(edited: Bool = false) -> (ShrinkersFlow, ReplacementSpy, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-live-flow-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 12_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader([liveAsset(size: 21_000_000, edited: edited)]),
            services: spy.makeServices(history: history, stagingRoot: staging)
        )
        return (flow, spy, root)
    }

    @Test func focusedConvertToStillCanPreviewAndReplaceInPlace() async throws {
        let (flow, spy, root) = makeFlow()
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        #expect(flow.canChooseLivePhotoAction)
        #expect(!flow.canCompressFocused, "a Live Photo needs a chosen variant first")

        await flow.chooseLivePhotoAction(.convertToStill)
        let prepared = try #require(flow.focusedPreview)
        #expect(prepared.resolvedOutputKind == .photo)
        #expect(prepared.livePhotoAction == .convertToStill)
        #expect(spy.createdContexts.isEmpty)

        flow.markFocusedForReplacement()
        await flow.requestCommit()
        #expect(flow.focusedPreview == nil)
        #expect(flow.lastCommit?.replacedCount == 1)
        let updated = try #require(flow.report?.assets.first(where: { $0.localIdentifier == "copy-1" }))
        #expect(updated.kind == .photo)
        #expect(updated.isLivePhoto == false)
        #expect(updated.byteSize == 12_000_000)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "live-1" }) == false)
        #expect(flow.isKept(updated), "a replacement copy stays kept so future scans skip it")
    }

    @Test func focusedCompressLivePhotoKeepsLiveState() async throws {
        let (flow, spy, root) = makeFlow()
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        await flow.chooseLivePhotoAction(.compressLivePhoto, stillFrameTime: 0.5)
        let prepared = try #require(flow.focusedPreview)
        #expect(prepared.resolvedOutputKind == .livePhoto)
        #expect(prepared.copyMotionURL != nil)

        flow.markFocusedForReplacement()
        await flow.requestCommit()
        #expect(spy.createdContexts.first?.kind == .livePhoto)
        let updated = try #require(flow.report?.assets.first(where: { $0.localIdentifier == "copy-1" }))
        #expect(updated.kind == .livePhoto)
        #expect(updated.isLivePhoto == true)
        #expect(flow.focusedPreviewFailure == nil)
    }

    @Test func focusedLivePreviewUsesSelectedFrameAndKeepDiscardsIt() async throws {
        let (flow, spy, root) = makeFlow()
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        await flow.chooseLivePhotoAction(.compressLivePhoto, stillFrameTime: 0.75)
        let prepared = try #require(flow.focusedPreview)
        #expect(prepared.livePhotoStillFrameTime == 0.75)
        #expect(spy.liveCompressPlans.first?.stillFrameTime == 0.75)

        flow.keepFocused()
        #expect(flow.focusedPreview == nil)
        #expect(spy.createdContexts.isEmpty)
        #expect(flow.report?.assets.first?.localIdentifier == "live-1")
        #expect(flow.isKept(flow.report!.assets[0]))
        #expect(!FileManager.default.fileExists(atPath: prepared.stagingDirectory.path))
    }

    @Test func editedLivePhotoOffersNoActions() async throws {
        let (flow, _, root) = makeFlow(edited: true)
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        #expect(flow.focusedAsset == nil)
        #expect(!flow.canChooseLivePhotoAction)
        #expect(!flow.canCompressFocused)
    }
}
