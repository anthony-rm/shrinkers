import Foundation
import Testing
@testable import ShrinkersCore

private final class SpyUndoer: LibraryUndoing, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var undoCallCount = 0
    private(set) var undoneEntries: [HistoryEntry] = []
    var outcome: UndoOutcome = .restored(restoredIdentifier: "restored-asset")

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func undo(_ entry: HistoryEntry) async -> UndoOutcome {
        withLock {
            undoCallCount += 1
            undoneEntries.append(entry)
            return outcome
        }
    }

    func setOutcome(_ outcome: UndoOutcome) {
        lock.lock()
        self.outcome = outcome
        lock.unlock()
    }
}

@MainActor
@Suite struct PreviewAndUndoTests {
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
    }

    private func makeHarness(
        assets: [AssetSnapshot],
        spy: ReplacementSpy? = nil,
        undoer: (any LibraryUndoing)? = nil,
        settingsStore: CompressionSettingsStore? = nil
    ) -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-preview-\(UUID().uuidString)", isDirectory: true)
        let spy = spy ?? ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true),
            undoer: undoer
        )
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader(assets),
            services: services,
            sessionStore: nil,
            settingsStore: settingsStore
        )
        return Harness(flow: flow, spy: spy, root: root, history: history)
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

    @Test func preparingCopiesDoesNotTouchLibraryUntilApproved() async throws {
        let harness = makeHarness(assets: [video()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()

        await harness.flow.startQueue()

        #expect(harness.flow.phase == .preview)
        let prepared = try #require(harness.flow.previewCurrent)
        #expect(FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(FileManager.default.fileExists(atPath: prepared.original.url.path))
        #expect(prepared.copyBytes == 20_000_000)
        #expect(prepared.sourceBytes == 200_000_000)
        #expect(prepared.savedBytes == 180_000_000)
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(try harness.history.entries().isEmpty)

        await harness.flow.approvePreviewCurrent()

        #expect(harness.flow.phase == .summary)
        #expect(harness.spy.createdContexts.count == 1)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
        #expect(!FileManager.default.fileExists(atPath: prepared.stagingDirectory.path))
    }

    @Test func keepingPreviewDiscardsCopyAndRecordsKept() async throws {
        let harness = makeHarness(assets: [video()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()
        let prepared = try #require(harness.flow.previewCurrent)

        harness.flow.keepPreviewCurrent()

        #expect(harness.flow.phase == .summary)
        #expect(harness.flow.run?.summary?.keptCount == 1)
        #expect(harness.flow.run?.summary?.replacedCount == 0)
        #expect(harness.flow.run?.summary?.results.first?.keptReason == "Kept after preview.")
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(!FileManager.default.fileExists(atPath: prepared.stagingDirectory.path))
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
        #expect(entries.first?.reason == "Kept after preview.")
    }

    @Test func missingPreviewMediaStillUsesVerifiedStagingPaths() async throws {
        let harness = makeHarness(assets: [photo(), video("v2")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()
        #expect(harness.flow.previewQueue.map(\.id) == ["v2", "p1"])
        #expect(harness.flow.previewRemainingCount == 2)

        harness.flow.keepAllRemainingPreviews()

        #expect(harness.flow.phase == .summary)
        #expect(harness.flow.run?.summary?.keptCount == 2)
        #expect(harness.flow.run?.summary?.stoppedEarly == false)
        #expect(harness.spy.createdContexts.isEmpty)
    }

    @Test func approveAllRemainingReplacesEveryPreparedItem() async {
        let harness = makeHarness(assets: [video(), photo()])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()

        await harness.flow.approveAllRemainingPreviews()

        #expect(harness.flow.phase == .summary)
        #expect(harness.flow.run?.summary?.replacedCount == 2)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"], ["p1"]])
    }

    @Test func autoReplaceSettingSkipsPreview() async throws {
        let suite = "shrinkers-flow-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settingsStore = CompressionSettingsStore(defaults: defaults)
        let harness = makeHarness(assets: [video()], settingsStore: settingsStore)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        harness.flow.autoReplaceAfterCompression = true

        await harness.flow.startQueue()

        #expect(harness.flow.phase == .summary)
        #expect(harness.flow.run?.summary?.replacedCount == 1)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
        #expect(settingsStore.load().autoReplaceAfterCompression)
    }

    @Test func overridesPersistAcrossFlowInstances() async {
        let suite = "shrinkers-flow-overrides-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CompressionSettingsStore(defaults: defaults)

        let first = makeHarness(assets: [video()], settingsStore: store)
        defer { try? FileManager.default.removeItem(at: first.root) }
        await first.flow.requestAccessThenScan()
        first.flow.selectAll()
        first.flow.encodingOverrides.photoQuality = 0.42
        first.flow.encodingOverrides.videoCodec = .h264
        first.flow.autoReplaceAfterCompression = true

        let second = makeHarness(assets: [video()], settingsStore: store)
        defer { try? FileManager.default.removeItem(at: second.root) }
        #expect(second.flow.encodingOverrides.photoQuality == 0.42)
        #expect(second.flow.encodingOverrides.videoCodec == .h264)
        #expect(second.flow.autoReplaceAfterCompression)

        second.flow.resetCompressionSettings()
        #expect(second.flow.encodingOverrides.isDefault)
        #expect(!second.flow.autoReplaceAfterCompression)
        #expect(store.load() == CompressionSettings())
    }

    @Test func undoRestoresReplacedItemAndUpdatesHistoryTotals() async throws {
        let undoer = SpyUndoer()
        let harness = makeHarness(assets: [video()], undoer: undoer)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()
        await harness.flow.approvePreviewCurrent()

        #expect(harness.flow.phase == .summary)
        #expect(harness.flow.historyEntries.count == 1)
        let replacedEntry = try #require(harness.flow.historyEntries.first)
        let backupPath = try #require(replacedEntry.undo?.backupPath)
        #expect(FileManager.default.fileExists(atPath: backupPath))
        #expect(replacedEntry.undo?.metadata.creationDate == video().creationDate)
        #expect(harness.flow.canUndo(replacedEntry))
        #expect(harness.flow.canUndoLastReplacement)
        #expect(harness.flow.historyTotals.replacedCount == 1)
        #expect(harness.flow.historyTotals.savedBytes == 180_000_000)

        await harness.flow.undoLastReplacement()

        #expect(undoer.undoCallCount == 1)
        #expect(undoer.undoneEntries.first?.id == replacedEntry.id)
        #expect(harness.flow.historyEntries.count == 2)
        let undoEntry = try #require(harness.flow.historyEntries.last)
        #expect(undoEntry.outcome == .undone)
        #expect(undoEntry.undoneRecordID == replacedEntry.id)
        #expect(undoEntry.copyIdentifier == "restored-asset")
        #expect(harness.flow.undoneRecordIDs.contains(replacedEntry.id))
        #expect(!harness.flow.canUndo(replacedEntry))
        #expect(!harness.flow.canUndoLastReplacement)
        #expect(harness.flow.historyTotals.replacedCount == 0)
        #expect(harness.flow.historyTotals.undoneCount == 1)
        #expect(harness.flow.historyTotals.savedBytes == 0)
        #expect(!FileManager.default.fileExists(atPath: backupPath))
    }

    @Test func failedUndoKeepsHistoryAndReportsReason() async throws {
        let undoer = SpyUndoer()
        undoer.setOutcome(.failed("The compressed copy is no longer in Photos."))
        let harness = makeHarness(assets: [video()], undoer: undoer)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()
        await harness.flow.approvePreviewCurrent()
        let entry = try #require(harness.flow.historyEntries.first)

        await harness.flow.undo(entry: entry)

        #expect(undoer.undoCallCount == 1)
        #expect(harness.flow.historyEntries.count == 1)
        #expect(harness.flow.undoMessage == "The compressed copy is no longer in Photos.")
        #expect(harness.flow.canUndo(entry))
        #expect(harness.flow.historyTotals.replacedCount == 1)
    }

    @Test func undoUnavailableWithoutUndoerOrBackupFile() async throws {
        let harness = makeHarness(assets: [video()], undoer: nil)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        harness.flow.selectAll()
        await harness.flow.startQueue()
        await harness.flow.approvePreviewCurrent()
        let entry = try #require(harness.flow.historyEntries.first)
        #expect(entry.undo != nil)
        #expect(!harness.flow.canUndo(entry))
        #expect(!harness.flow.canUndoLastReplacement)

        let undoer = SpyUndoer()
        let second = makeHarness(assets: [video()], undoer: undoer)
        defer { try? FileManager.default.removeItem(at: second.root) }
        await second.flow.requestAccessThenScan()
        second.flow.selectAll()
        await second.flow.startQueue()
        await second.flow.approvePreviewCurrent()
        let secondEntry = try #require(second.flow.historyEntries.first)
        let backup = try #require(secondEntry.undo?.backupPath)
        try FileManager.default.removeItem(atPath: backup)
        second.flow.refreshHistory()
        #expect(!second.flow.canUndo(secondEntry))
    }
}

@Suite struct UndoBackupStoreTests {
    @Test func storesRemovesAndPrunesBackups() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-backups-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = UndoBackupStore(root: root)
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-source-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: source) }
        try Data(repeating: 1, count: 1024).write(to: source)

        let first = try store.store(originalURL: source, recordID: "r1", fileExtension: "bin")
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(first.lastPathComponent == "original.bin")
        #expect(store.totalBytes() == 1024)

        store.remove(backupPath: first.path)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))

        // Age-based pruning.
        let old = try store.store(originalURL: source, recordID: "old")
        let fresh = try store.store(originalURL: source, recordID: "fresh")
        let past = Date(timeIntervalSinceNow: -40 * 86_400)
        try FileManager.default.setAttributes(
            [.modificationDate: past], ofItemAtPath: old.deletingLastPathComponent().path
        )
        let removedByAge = store.prune(maxAge: 30 * 86_400, maxTotalBytes: 10_000)
        #expect(removedByAge == 1)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))

        // Size-based pruning keeps the newest backups under the cap.
        let second = try store.store(originalURL: source, recordID: "second")
        let third = try store.store(originalURL: source, recordID: "third")
        let earlier = Date(timeIntervalSinceNow: -60)
        let newer = Date(timeIntervalSinceNow: -30)
        try FileManager.default.setAttributes(
            [.modificationDate: earlier], ofItemAtPath: fresh.deletingLastPathComponent().path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: newer], ofItemAtPath: second.deletingLastPathComponent().path
        )
        let removedBySize = store.prune(maxAge: 30 * 86_400, maxTotalBytes: 2048)
        #expect(removedBySize == 1)
        #expect(FileManager.default.fileExists(atPath: third.path))
        #expect(!FileManager.default.fileExists(atPath: fresh.path))
    }
}

@Suite struct HistoryUndoTests {
    private func entry(_ id: String, outcome: HistoryOutcome, source: Int64 = 100, result: Int64 = 40,
                       undoneRecordID: String? = nil) -> HistoryEntry {
        HistoryEntry(
            recordID: id, assetIdentifier: "asset-\(id)", kind: "video", preset: "balanced",
            sourceBytes: source, resultBytes: result, outcome: outcome,
            copyIdentifier: "copy-\(id)", undoneRecordID: undoneRecordID
        )
    }

    @Test func totalsExcludeUndoneReplacements() {
        let entries = [
            entry("a", outcome: .replaced),
            entry("b", outcome: .replaced, source: 200, result: 100),
            entry("keep", outcome: .kept),
            entry("undo-a", outcome: .undone, undoneRecordID: "a"),
        ]
        let totals = HistoryTotals.compute(entries)
        #expect(totals.replacedCount == 1)
        #expect(totals.keptCount == 1)
        #expect(totals.undoneCount == 1)
        #expect(totals.savedBytes == 100)
        #expect(totals.compressedSourceBytes == 200)
        #expect(totals.compressedResultBytes == 100)
    }

    @Test func legacyHistoryEntriesDecodeWithoutNewFields() throws {
        let legacy = Data("""
        [{"completedAt":1700000000,"assetIdentifier":"v1","kind":"video","preset":"balanced",
          "sourceBytes":1000,"resultBytes":400,"outcome":"replaced","copyIdentifier":"copy-1",
          "pixelWidth":1920,"pixelHeight":1080,"duration":12}]
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let entries = try decoder.decode([HistoryEntry].self, from: legacy)
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.outcome == .replaced)
        #expect(entry.recordID == nil)
        #expect(entry.undo == nil)
        #expect(entry.undoneRecordID == nil)
        #expect(entry.savedBytes == 600)
        #expect(HistoryTotals.compute(entries).replacedCount == 1)
    }

    @Test func historyLogRoundTripsUndoMetadata() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let metadata = ItemMetadata(
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            location: PhotoLocation(latitude: 48.8566, longitude: 2.3522),
            isFavorite: true, isHidden: false, hasAdjustments: true,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            albums: [AlbumMembership(id: "album-1", title: "Trip")],
            title: "Sunset", caption: "At the lake", keywords: ["summer", "lake"]
        )
        let undo = HistoryUndo(backupPath: "/tmp/backup/original.mov", metadata: metadata, originalKind: "video")
        let original = HistoryEntry(
            assetIdentifier: "v1", kind: "video", preset: "balanced",
            sourceBytes: 1000, resultBytes: 400, outcome: .replaced,
            copyIdentifier: "copy-1", undo: undo
        )
        try log.append(original)
        let stored = try log.entries()
        let saved = try #require(stored.first)
        #expect(saved.recordID != nil)
        #expect(saved.undo == undo)
        #expect(saved.undo?.metadata == metadata)

        let undoEntry = HistoryEntry(
            assetIdentifier: "v1", kind: "video", preset: "balanced",
            sourceBytes: 400, resultBytes: 1000, outcome: .undone,
            reason: "Original restored.", copyIdentifier: "restored-1",
            undoneRecordID: saved.id
        )
        try log.append(undoEntry)
        let all = try log.entries()
        #expect(all.count == 2)
        #expect(all.last?.undoneRecordID == saved.id)
    }
}
