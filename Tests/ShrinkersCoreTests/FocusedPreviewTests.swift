import Foundation
import Testing
@testable import ShrinkersCore

@MainActor
@Suite struct FocusedPreviewTests {
    private struct GrantedAccess: LibraryAccess {
        func currentStatus() async -> LibraryAccessStatus { .granted }
        func requestAccess() async -> LibraryAccessStatus { .granted }
    }

    private final class FixedLoader: LibraryLoader, @unchecked Sendable {
        var assets: [AssetSnapshot]
        init(_ assets: [AssetSnapshot]) { self.assets = assets }
        func loadAll() async throws -> [AssetSnapshot] { assets }
    }

    private struct Harness {
        let flow: ShrinkersFlow
        let spy: ReplacementSpy
        let root: URL
        let history: HistoryLog
        let stagingRoot: URL
    }

    private func makeHarness(assets: [AssetSnapshot]) -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-focused-preview-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(history: history, stagingRoot: stagingRoot)
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader(assets),
            services: services
        )
        return Harness(flow: flow, spy: spy, root: root, history: history, stagingRoot: stagingRoot)
    }

    private func video(
        _ id: String = "v1", size: Int64 = 200_000_000, edited: Bool = false
    ) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 60,
            hasAdjustments: edited,
            byteSize: size, modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: "public.quicktime-movie"
        )
    }

    private func photo(_ id: String = "p1", size: Int64 = 80_000_000) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_699_000_000),
            pixelWidth: 4032, pixelHeight: 3024, byteSize: size,
            modificationDate: Date(timeIntervalSince1970: 1_699_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    private func stagedNames(_ root: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    @Test func focusedPreviewPreparesWithoutTouchingLibraryThenReplacesInPlace() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        #expect(harness.flow.focusedAsset?.localIdentifier == "v1")
        #expect(harness.flow.canPreviewFocusedAsset)

        await harness.flow.prepareFocusedPreview()

        #expect(harness.flow.phase == .report)
        #expect(harness.flow.isPreparingFocusedPreview == false)
        let prepared = try #require(harness.flow.focusedPreview)
        #expect(prepared.asset.localIdentifier == "v1")
        #expect(FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(FileManager.default.fileExists(atPath: prepared.original.url.path))
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(try harness.history.entries().isEmpty)
        #expect(harness.flow.canPreviewFocusedAsset == false)

        await harness.flow.replaceFocusedPreview()

        #expect(harness.flow.phase == .report)
        #expect(harness.flow.focusedPreview == nil)
        #expect(harness.flow.focusedPreviewFailure == nil)
        #expect(harness.spy.createdContexts.count == 1)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .replaced)
        #expect(entries.first?.assetIdentifier == "v1")
        let updated = try #require(harness.flow.report?.assets.first(where: { $0.localIdentifier == "copy-1" }))
        #expect(updated.byteSize == 20_000_000)
        #expect(updated.hasAdjustments == false)
        #expect(harness.flow.report?.assets.contains(where: { $0.localIdentifier == "v1" }) == false)
        #expect(harness.flow.decisions["v1"] == nil)
        #expect(harness.flow.decisions["copy-1"] == .keep)
        #expect(harness.flow.lastReplacedFocusedItem?.isReplaced == true)
        #expect(harness.flow.lastReplacedFocusedItem?.savedBytes == 180_000_000)
        #expect(harness.flow.focusedAsset?.localIdentifier == "p1")
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: prepared.copyURL.path))
    }

    @Test func keepFocusedPreviewDiscardsCopyAndRecordsKept() async throws {
        let harness = makeHarness(assets: [video("v1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        await harness.flow.prepareFocusedPreview()
        let prepared = try #require(harness.flow.focusedPreview)

        harness.flow.keepFocusedPreview()

        #expect(harness.flow.phase == .report)
        #expect(harness.flow.focusedPreview == nil)
        #expect(harness.flow.focusedAsset?.localIdentifier == "v1")
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
        #expect(entries.first?.reason == "Kept after preview.")
    }

    @Test func changingFocusOrSettingsDiscardsPreparedPreviewSilently() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        await harness.flow.prepareFocusedPreview()
        let prepared = try #require(harness.flow.focusedPreview)

        harness.flow.focus(on: photo("p1"))

        #expect(harness.flow.focusedPreview == nil)
        #expect(!FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(try harness.history.entries().isEmpty)

        await harness.flow.prepareFocusedPreview()
        #expect(harness.flow.focusedPreview?.asset.localIdentifier == "p1")
        harness.flow.preset = .max
        #expect(harness.flow.focusedPreview == nil)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(try harness.history.entries().isEmpty)
    }

    @Test func editedFocusedItemRequiresDisclosureBeforeReplacing() async throws {
        let harness = makeHarness(assets: [video("v1", edited: true)])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        await harness.flow.prepareFocusedPreview()
        #expect(harness.flow.focusedPreview != nil)

        await harness.flow.replaceFocusedPreview()

        #expect(harness.flow.editedDisclosurePresented)
        #expect(harness.flow.editedDisclosureIsFocusedReplacement)
        #expect(harness.flow.editedDisclosureItemCount == 1)
        #expect(harness.flow.focusedPreview != nil)
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)

        await harness.flow.confirmEditedDisclosureAndStart()

        #expect(!harness.flow.editedDisclosurePresented)
        #expect(harness.spy.createdContexts.count == 1)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
        #expect(harness.flow.phase == .report)
        #expect(harness.flow.focusedPreview == nil)
    }

    @Test func previewVerificationFailureKeepsOriginalAndReportsReason() async throws {
        let harness = makeHarness(assets: [video("v1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.verificationFailures = [.notSmaller(originalBytes: 200_000_000, copyBytes: 20_000_000)]
        await harness.flow.requestAccessThenScan()

        await harness.flow.prepareFocusedPreview()

        #expect(harness.flow.phase == .report)
        #expect(harness.flow.focusedPreview == nil)
        #expect(harness.flow.isPreparingFocusedPreview == false)
        let reason = try #require(harness.flow.focusedPreviewFailure)
        #expect(reason.contains("Verification failed"))
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
        #expect(harness.flow.report?.assets.map(\.localIdentifier) == ["v1"])
    }

    @Test func replaceFailureStaysOnReportWithReasonAndKeepsOriginal() async throws {
        let harness = makeHarness(assets: [video("v1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.cloudConfirmation = .unconfirmed("The copy is only in iCloud.")
        await harness.flow.requestAccessThenScan()
        await harness.flow.prepareFocusedPreview()

        await harness.flow.replaceFocusedPreview()

        #expect(harness.flow.phase == .report)
        #expect(harness.flow.focusedPreview == nil)
        let reason = try #require(harness.flow.focusedPreviewFailure)
        #expect(reason.contains("iCloud"))
        #expect(harness.flow.lastReplacedFocusedItem == nil)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(harness.flow.report?.assets.map(\.localIdentifier) == ["v1"])
        #expect(harness.flow.decisions["v1"] != .keep)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
    }

    @Test func batchQueueDiscardsFocusedPreviewBeforeStarting() async throws {
        let harness = makeHarness(assets: [video("v1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        #expect(harness.flow.selectedIdentifiers.isEmpty)
        harness.flow.selectAll()
        await harness.flow.prepareFocusedPreview()
        let prepared = try #require(harness.flow.focusedPreview)

        await harness.flow.startQueue()

        #expect(harness.flow.phase == .preview)
        #expect(harness.flow.focusedPreview == nil)
        #expect(!FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(harness.flow.previewQueue.count == 1)
    }
}
