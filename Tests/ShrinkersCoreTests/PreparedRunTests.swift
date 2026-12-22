import Foundation
import Testing
@testable import ShrinkersCore

@MainActor
@Suite struct PreparedRunPersistenceTests {
    private struct GrantedAccess: LibraryAccess {
        func currentStatus() async -> LibraryAccessStatus { .granted }
        func requestAccess() async -> LibraryAccessStatus { .granted }
    }

    private final class CountingLoader: LibraryLoader, @unchecked Sendable {
        let assets: [AssetSnapshot]
        private(set) var loadCount = 0
        init(_ assets: [AssetSnapshot]) { self.assets = assets }
        func loadAll() async throws -> [AssetSnapshot] {
            loadCount += 1
            return assets
        }
    }

    private func video(_ id: String) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 60,
            byteSize: 200_000_000,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    private func photo(_ id: String) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_699_000_000),
            pixelWidth: 4032, pixelHeight: 3024, byteSize: 80_000_000,
            modificationDate: Date(timeIntervalSince1970: 1_699_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    private struct Harness {
        let root: URL
        let staging: URL
        let store: PreparedRunStore
        let spy: ReplacementSpy

        @MainActor
        func makeFlow(assets: [AssetSnapshot]) -> (ShrinkersFlow, CountingLoader) {
            let loader = CountingLoader(assets)
            let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
            let services = spy.makeServices(history: history, stagingRoot: staging)
            let flow = ShrinkersFlow(
                access: GrantedAccess(),
                loader: loader,
                services: services,
                preparedRunStore: store
            )
            return (flow, loader)
        }
    }

    private func makeHarness() -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-prepared-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        return Harness(
            root: root, staging: staging,
            store: PreparedRunStore(fileURL: root.appendingPathComponent("PreparedRun.json")),
            spy: spy
        )
    }

    @Test func quitDuringPreviewResumesWithoutRepreparing() async {
        let harness = makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let assets = [video("v1"), photo("p1")]

        let (first, _) = harness.makeFlow(assets: assets)
        await first.requestAccessThenScan()
        first.selectAll()
        await first.startQueue()
        #expect(first.phase == .preview)
        #expect(first.previewQueue.count == 2)
        #expect(harness.store.load()?.remaining.count == 2)

        // Relaunch: the same prepared queue is restored and no scan or
        // preparation runs.
        let (second, loader) = harness.makeFlow(assets: assets)
        await second.resumeIfPossible()
        #expect(second.phase == .preview)
        #expect(loader.loadCount == 0)
        #expect(harness.spy.exportCallCount == 2)
        #expect(second.previewQueue.map(\.id) == ["v1", "p1"])
        #expect(second.previewRemainingCount == 2)

        await second.approvePreviewCurrent()
        #expect(second.phase == .preview)
        #expect(harness.store.load()?.remaining.map(\.id) == ["p1"])
        #expect(harness.store.load()?.results.count == 1)

        await second.keepPreviewCurrent()
        #expect(second.phase == .summary)
        #expect(second.run?.summary?.plannedCount == 2)
        #expect(second.run?.summary?.results.count == 2)
        #expect(second.run?.summary?.stoppedEarly == false)
        #expect(harness.store.load() == nil)
    }

    @Test func restoredRunKeepsResultsFromBeforeQuit() async {
        let harness = makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let assets = [video("v1"), photo("p1")]

        let (first, _) = harness.makeFlow(assets: assets)
        await first.requestAccessThenScan()
        first.selectAll()
        await first.startQueue()
        await first.approvePreviewCurrent()
        #expect(harness.store.load()?.remaining.map(\.id) == ["p1"])

        let (second, _) = harness.makeFlow(assets: assets)
        await second.resumeIfPossible()
        #expect(second.phase == .preview)
        #expect(second.previewQueue.map(\.id) == ["p1"])
        await second.approvePreviewCurrent()
        #expect(second.phase == .summary)
        #expect(second.run?.summary?.plannedCount == 2)
        #expect(second.run?.summary?.replacedCount == 2)
    }

    @Test func missingStagedFilesDiscardManifestAndScanNormally() async {
        let harness = makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let assets = [video("v1")]

        let (first, _) = harness.makeFlow(assets: assets)
        await first.requestAccessThenScan()
        first.selectAll()
        await first.startQueue()
        #expect(first.phase == .preview)
        try? FileManager.default.removeItem(at: harness.staging)

        let (second, loader) = harness.makeFlow(assets: assets)
        await second.resumeIfPossible()
        #expect(second.phase == .report)
        #expect(loader.loadCount == 1)
        #expect(harness.store.load() == nil)
    }

    @Test func rescanDiscardsPreparedRun() async {
        let harness = makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let (flow, _) = harness.makeFlow(assets: [video("v1")])
        await flow.requestAccessThenScan()
        flow.selectAll()
        await flow.startQueue()
        #expect(flow.phase == .preview)

        await flow.rescan()
        #expect(flow.phase == .report)
        #expect(harness.store.load() == nil)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: harness.staging.path)) ?? []
        #expect(leftovers.isEmpty)
    }
}
