import Foundation
import Testing
@testable import ShrinkersCore

@MainActor
@Suite struct PreviewNavigationTests {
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
        let root: URL
    }

    private func makeHarness(assets: [AssetSnapshot]) async -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-preview-nav-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true)
        )
        let flow = ShrinkersFlow(
            access: GrantedAccess(), loader: FixedLoader(assets),
            services: services, sessionStore: nil
        )
        await flow.requestAccessThenScan()
        flow.selectAll()
        await flow.startQueue()
        return Harness(flow: flow, spy: spy, root: root)
    }

    private func video(_ id: String = "v1") -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 60,
            byteSize: 200_000_000, modificationDate: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    private func photo(_ id: String = "p1") -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_699_000_000),
            pixelWidth: 4032, pixelHeight: 3024, byteSize: 80_000_000,
            modificationDate: Date(timeIntervalSince1970: 1_699_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    @Test func viewedNavigationMovesWithinRemainingQueueAndBetweenKinds() async throws {
        let harness = await makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        #expect(flow.previewQueue.map(\.id) == ["v1", "p1"])
        #expect(flow.previewViewedIndex == 0)
        #expect(flow.previewViewedItem?.id == "v1")
        #expect(flow.previewViewedPosition == 1)

        flow.previewFocusPrevious()
        #expect(flow.previewViewedIndex == 0)

        flow.previewFocusNext()
        #expect(flow.previewViewedItem?.id == "p1")
        #expect(flow.previewViewedPosition == 2)
        flow.previewFocusNext()
        #expect(flow.previewViewedItem?.id == "p1")

        flow.previewFocusNextKind()
        #expect(flow.previewViewedItem?.id == "p1")
        flow.previewFocusPreviousKind()
        #expect(flow.previewViewedItem?.id == "v1")

        #expect(!flow.previewFullscreen)
        flow.togglePreviewFullscreen()
        #expect(flow.previewFullscreen)
        flow.previewFocusNext()
        #expect(flow.previewViewedItem?.id == "p1")
        flow.closePreviewFullscreen()
        #expect(!flow.previewFullscreen)
    }

    @Test func decidingAViewedItemAheadOfCursorReordersOnlyThatItem() async throws {
        let harness = await makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        flow.previewFocusNext()
        #expect(flow.previewViewedItem?.id == "p1")
        flow.openPreviewFullscreen()

        await flow.approvePreviewViewed()
        #expect(harness.spy.deletedIdentifierBatches == [["p1"]])
        #expect(flow.phase == .preview)
        #expect(flow.previewCurrent?.id == "v1")
        #expect(flow.previewViewedItem?.id == "v1")
        #expect(flow.previewRemainingCount == 1)
        #expect(flow.previewFullscreen)

        flow.keepPreviewViewed()
        #expect(flow.phase == .summary)
        #expect(flow.previewViewedItem == nil)
        #expect(!flow.previewFullscreen)
        #expect(flow.run?.summary?.plannedCount == 2)
        #expect(flow.run?.summary?.replacedCount == 1)
        #expect(flow.run?.summary?.keptCount == 1)
    }

    @Test func fullscreenResetsWhenPreviewEndsOrIsDiscarded() async throws {
        let harness = await makeHarness(assets: [photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        flow.openPreviewFullscreen()
        #expect(flow.previewFullscreen)
        flow.keepPreviewViewed()
        #expect(flow.phase == .summary)
        #expect(!flow.previewFullscreen)
        #expect(flow.previewViewedIndex == 0)
    }

    @Test func previewFullscreenIgnoredOutsidePreview() async {
        let flow = ShrinkersFlow(
            access: GrantedAccess(), loader: FixedLoader([]), services: .disabled()
        )
        await flow.requestAccessThenScan()
        flow.togglePreviewFullscreen()
        flow.openPreviewFullscreen()
        #expect(!flow.previewFullscreen)
        #expect(flow.previewViewedItem == nil)
    }
}
