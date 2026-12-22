import Foundation
import Testing
@testable import ShrinkersCore

@MainActor
@Suite struct DeleteTests {
    private struct GrantedAccess: LibraryAccess {
        func currentStatus() async -> LibraryAccessStatus { .granted }
        func requestAccess() async -> LibraryAccessStatus { .granted }
    }

    private final class FixedLoader: LibraryLoader, @unchecked Sendable {
        let assets: [AssetSnapshot]
        init(_ assets: [AssetSnapshot]) { self.assets = assets }
        func loadAll() async throws -> [AssetSnapshot] { assets }
    }

    private struct Harness {
        let flow: ShrinkersFlow
        let spy: ReplacementSpy
        let history: HistoryLog
        let root: URL
    }

    private func makeHarness(assets: [AssetSnapshot], folder: Bool = false) async -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-delete-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true),
            sourceIsFolder: folder
        )
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader(assets),
            services: services,
            sessionStore: nil
        )
        if folder {
            await flow.switchSource(
                access: GrantedAccess(), loader: FixedLoader(assets),
                services: services, sourceName: "Pictures"
            )
        } else {
            await flow.requestAccessThenScan()
        }
        return Harness(flow: flow, spy: spy, history: history, root: root)
    }

    private func video(_ id: String = "v1", size: Int64 = 200_000_000) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 60,
            byteSize: size, modificationDate: Date(timeIntervalSince1970: 1_700_000_100)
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

    @Test func deletionRequiresConfirmationAndCancelLeavesLibraryAlone() async throws {
        let harness = await makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow

        #expect(flow.selectedIdentifiers.isEmpty)
        flow.selectAll()
        flow.requestDeletionOfSelected()
        #expect(flow.deletionConfirmationPresented)
        #expect(Set(flow.pendingDeletion.map(\.localIdentifier)) == ["v1", "p1"])
        #expect(flow.deletionCandidateBytes == 280_000_000)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)

        flow.cancelDeletion()
        #expect(!flow.deletionConfirmationPresented)
        #expect(flow.pendingDeletion.isEmpty)
        #expect(flow.report?.assetCount == 2)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(flow.phase == .report)
    }

    @Test func confirmedDeletionRemovesItemsUpdatesFocusAndRecordsHistory() async throws {
        let harness = await makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        #expect(flow.focusedIdentifier == "v1")
        flow.setDecision(.keep, for: flow.report!.assets[1])

        flow.requestDeletion(of: flow.report!.assets[0])
        #expect(flow.pendingDeletion.map(\.localIdentifier) == ["v1"])
        await flow.confirmDeletion()

        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
        #expect(flow.report?.assets.map(\.localIdentifier) == ["p1"])
        #expect(flow.focusedIdentifier == "p1")
        #expect(flow.decisions["v1"] == nil)
        #expect(flow.decisions["p1"] == .keep)
        #expect(flow.phase == .report)
        #expect(flow.deletionFailureMessage == nil)
        #expect(!flow.deletionConfirmationPresented)
        #expect(flow.pendingDeletion.isEmpty)

        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .deleted)
        #expect(entries.first?.assetIdentifier == "v1")
        #expect(entries.first?.sourceBytes == 200_000_000)
        #expect(entries.first?.resultBytes == 0)
        #expect(entries.first?.reason == "Moved to Recently Deleted.")
        #expect(flow.historyTotals.deletedCount == 1)
        #expect(flow.historyTotals.deletedBytes == 200_000_000)
        #expect(flow.historyTotals.savedBytes == 0)
        #expect(flow.historyTotals.spaceFreedBytes == 200_000_000)
        #expect(!flow.canUndoLastReplacement)
    }

    @Test func folderDeletionUsesTrashWording() async throws {
        let harness = await makeHarness(assets: [photo()], folder: true)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        flow.requestDeletion(of: flow.report!.assets)
        await flow.confirmDeletion()
        #expect(flow.report?.assetCount == 0)
        let entries = try harness.history.entries()
        #expect(entries.first?.outcome == .deleted)
        #expect(entries.first?.reason == "Moved to the Trash.")
        #expect(entries.first?.sourceWasFolder == true)
    }

    @Test func partialFailureKeepsFailedItemsAndReportsWhy() async throws {
        let harness = await makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.deleteOutcome = DeletionOutcome(deleted: ["v1"], failed: ["p1": "No access."])
        let flow = harness.flow
        flow.selectAll()
        flow.requestDeletionOfSelected()
        await flow.confirmDeletion()

        #expect(flow.report?.assets.map(\.localIdentifier) == ["p1"])
        #expect(flow.deletionFailureMessage == "1 of 2 items couldn't be deleted. No access.")
        let entries = try harness.history.entries()
        #expect(entries.map(\.assetIdentifier) == ["v1"])
        #expect(flow.historyTotals.deletedCount == 1)
        #expect(flow.historyTotals.deletedBytes == 200_000_000)
        #expect(flow.pendingDeletion.isEmpty)
    }

    @Test func totalFailureLeavesReportUnchanged() async throws {
        let harness = await makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.deleteOutcome = DeletionOutcome(
            deleted: [], failed: ["v1": "No access.", "p1": "No access."]
        )
        let flow = harness.flow
        flow.selectAll()
        flow.requestDeletionOfSelected()
        await flow.confirmDeletion()

        #expect(flow.report?.assetCount == 2)
        #expect(flow.deletionFailureMessage == "Nothing was deleted. No access.")
        #expect((try harness.history.entries()).isEmpty)
        flow.dismissDeletionFailure()
        #expect(flow.deletionFailureMessage == nil)
    }

    @Test func thrownErrorIsReportedAndNothingDisappears() async throws {
        let harness = await makeHarness(assets: [video()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.deleteError = SpyError("Denied")
        let flow = harness.flow
        flow.requestDeletion(of: flow.report!.assets)
        await flow.confirmDeletion()
        #expect(flow.report?.assetCount == 1)
        #expect(flow.deletionFailureMessage == "Nothing was deleted. Denied")
        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
    }

    @Test func emptyOutcomeWithoutFailuresReportsNothingDeleted() async throws {
        let harness = await makeHarness(assets: [video()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.deleteOutcome = DeletionOutcome(deleted: [], failed: [:])
        let flow = harness.flow
        flow.requestDeletion(of: flow.report!.assets)
        await flow.confirmDeletion()
        #expect(flow.report?.assetCount == 1)
        #expect(flow.deletionFailureMessage == "Nothing was deleted.")
    }

    @Test func historyTotalsIncludeDeletedSpaceFreed() {
        let entries = [
            HistoryEntry(
                assetIdentifier: "a", kind: "video", preset: "balanced",
                sourceBytes: 100, resultBytes: 40, outcome: .replaced
            ),
            HistoryEntry(
                assetIdentifier: "b", kind: "photo", preset: "balanced",
                sourceBytes: 500, resultBytes: 0, outcome: .deleted
            ),
            HistoryEntry(
                assetIdentifier: "c", kind: "photo", preset: "balanced",
                sourceBytes: 30, resultBytes: 30, outcome: .kept
            ),
        ]
        let totals = HistoryTotals.compute(entries)
        #expect(totals.replacedCount == 1)
        #expect(totals.keptCount == 1)
        #expect(totals.deletedCount == 1)
        #expect(totals.savedBytes == 60)
        #expect(totals.deletedBytes == 500)
        #expect(totals.spaceFreedBytes == 560)
    }
}
