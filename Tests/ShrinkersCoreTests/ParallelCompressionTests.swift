import Foundation
import Testing
@testable import ShrinkersCore

private struct ParallelAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class ParallelLoader: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(_ assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
}

@MainActor
@Suite struct ParallelCompressionTests {
    private func photo(_ id: String, bytes: Int64) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 4032, pixelHeight: 3024, byteSize: bytes,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    private func makeHarness(limit: Int) -> (flow: ShrinkersFlow, spy: ReplacementSpy, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-parallel-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        spy.compressDelayNanoseconds = 150_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true)
        )
        let assets = [
            photo("p1", bytes: 100_000_000),
            photo("p2", bytes: 200_000_000),
            photo("p3", bytes: 300_000_000),
            photo("p4", bytes: 400_000_000),
        ]
        let flow = ShrinkersFlow(access: ParallelAccess(), loader: ParallelLoader(assets), services: services)
        flow.maxConcurrentCompressions = limit
        return (flow, spy, root)
    }

    @Test func defaultsToOneAndClampsPersistedValues() throws {
        #expect(CompressionSettings().maxConcurrentCompressions == 1)
        #expect(CompressionSettings(maxConcurrentCompressions: 9).maxConcurrentCompressions == 4)
        #expect(CompressionSettings(maxConcurrentCompressions: 0).maxConcurrentCompressions == 1)

        let legacy = #"{"overrides":{},"autoReplaceAfterCompression":true}"#
        let decoded = try JSONDecoder().decode(CompressionSettings.self, from: Data(legacy.utf8))
        #expect(decoded.autoReplaceAfterCompression)
        #expect(decoded.maxConcurrentCompressions == 1)

        let suite = "shrinkers-parallel-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CompressionSettingsStore(defaults: defaults, key: "settings")
        let saved = CompressionSettings(overrides: .none, autoReplaceAfterCompression: false, maxConcurrentCompressions: 3)
        store.save(saved)
        #expect(store.load().maxConcurrentCompressions == 3)
    }

    @Test func defaultRunStaysSequential() async throws {
        let harness = makeHarness(limit: 1)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()
        #expect(harness.flow.phase == .preview)
        #expect(harness.spy.compressCallCount == 4)
        #expect(harness.spy.maxActiveCompressions == 1)
    }

    @Test func parallelRunOverlapsEncodesAndKeepsSelectionOrder() async throws {
        let harness = makeHarness(limit: 2)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()

        #expect(harness.flow.phase == .preview)
        #expect(harness.spy.compressCallCount == 4)
        #expect(harness.spy.maxActiveCompressions == 2)
        #expect(harness.flow.previewQueue.map(\.id) == ["p4", "p3", "p2", "p1"])
        #expect(harness.flow.previewQueue.count == 4)
    }
}
