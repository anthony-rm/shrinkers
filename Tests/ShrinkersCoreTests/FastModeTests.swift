import Foundation
import Testing
@testable import ShrinkersCore

/// Fast mode: background compression queue, Compress all, and one Replace
/// pass over every compressed copy. Off by default; the default single-stage
/// behaviour is covered by ReviewStageTests.
@MainActor
@Suite struct FastModeTests {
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
        let stagingRoot: URL
    }

    private func makeHarness(
        assets: [AssetSnapshot],
        spy: ReplacementSpy? = nil,
        settingsStore: CompressionSettingsStore? = nil
    ) -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-fast-\(UUID().uuidString)", isDirectory: true)
        let spy = spy ?? ReplacementSpy()
        if spy.verificationCopyBytes == 0 { spy.verificationCopyBytes = 20_000_000 }
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let services = spy.makeServices(
            history: HistoryLog(fileURL: root.appendingPathComponent("History.json")),
            stagingRoot: stagingRoot
        )
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader(assets),
            services: services,
            settingsStore: settingsStore
        )
        return Harness(flow: flow, spy: spy, root: root, stagingRoot: stagingRoot)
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

    private func livePhoto(_ id: String = "l1", size: Int64 = 100_000_000) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_698_000_000),
            pixelWidth: 4032, pixelHeight: 3024, isLivePhoto: true, byteSize: size,
            modificationDate: Date(timeIntervalSince1970: 1_698_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    private func stagedNames(_ root: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, timeoutSpins: Int = 400
    ) async {
        for _ in 0..<timeoutSpins {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test func fastModeIsOffByDefaultPersistsAndNeedsConfirmation() async throws {
        let suite = "shrinkers-fast-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CompressionSettingsStore(defaults: defaults)
        #expect(store.load().fastMode == false)

        let legacy = Data(#"{"overrides":{"videoCodec":"hevc"},"autoReplaceAfterCompression":true}"#.utf8)
        let decoded = try JSONDecoder().decode(CompressionSettings.self, from: legacy)
        #expect(decoded.fastMode == false)

        let harness = makeHarness(assets: [photo()], settingsStore: store)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        #expect(!harness.flow.fastMode)

        harness.flow.requestEnableFastMode()
        #expect(harness.flow.fastModeConfirmationPresented)
        #expect(!harness.flow.fastMode, "turning the toggle on asks first")
        harness.flow.cancelEnableFastMode()
        #expect(!harness.flow.fastModeConfirmationPresented)
        #expect(!harness.flow.fastMode)

        harness.flow.requestEnableFastMode()
        harness.flow.confirmEnableFastMode()
        #expect(harness.flow.fastMode)
        #expect(store.load().fastMode)

        let second = makeHarness(assets: [photo()], settingsStore: store)
        defer { try? FileManager.default.removeItem(at: second.root) }
        #expect(second.flow.fastMode, "the mode persists across launches")
        second.flow.resetCompressionSettings()
        #expect(second.flow.fastMode, "reset only touches encoder settings")
        second.flow.fastMode = false
        #expect(!store.load().fastMode)
    }

    @Test func fastModeKeepsCompressingWhenFocusMovesAndShowsToVerify() async throws {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 80_000_000
        let harness = makeHarness(assets: [video("v1"), photo("p1")], spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        flow.fastMode = true
        #expect(flow.focusedAsset?.localIdentifier == "v1")

        let first = Task { await flow.compressFocused() }
        await waitUntil { spy.compressCallCount > 0 && flow.isCompressingFocused }
        #expect(flow.isCompressingFocused)
        #expect(flow.compressingIDs == ["v1"])

        flow.focus(on: photo("p1"))
        #expect(flow.focusedAsset?.localIdentifier == "p1")
        #expect(flow.isCompressing(video("v1")), "moving focus keeps the encode running")
        #expect(!flow.isCompressingFocused)

        let second = Task { await flow.compressFocused() }
        await first.value
        await second.value

        #expect(spy.compressCallCount == 2)
        #expect(spy.maxActiveCompressions == 1, "background encodes stay serial")
        #expect(flow.focusedAsset?.localIdentifier == "p1")
        #expect(flow.focusedPreview?.asset.localIdentifier == "p1")
        #expect(flow.isPendingVerification(video("v1")))
        #expect(flow.isPendingVerification(photo("p1")))
        #expect(flow.markedReplacementCount == 2)
        #expect(flow.canCommitReplacements)
        #expect(spy.createdContexts.isEmpty, "compressing never touches the library")
        #expect(stagedNames(harness.stagingRoot).count == 2)

        flow.focus(on: video("v1"))
        #expect(flow.focusedPreview?.asset.localIdentifier == "v1")
    }

    @Test func normalModeStillCancelsCompressionWhenFocusMoves() async throws {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 80_000_000
        let harness = makeHarness(assets: [video("v1"), photo("p1")], spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        #expect(!flow.fastMode)

        let task = Task { await flow.compressFocused() }
        await waitUntil { spy.compressCallCount > 0 && flow.isCompressingFocused }
        flow.focus(on: photo("p1"))
        #expect(!flow.isCompressingAny)
        await task.value

        #expect(!flow.isPendingVerification(video("v1")))
        #expect(flow.markedReplacementCount == 0)
        #expect(!flow.canCommitReplacements)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
    }

    @Test func fastModeCompressAllEncodesEveryItemAndOneReplaceCommitsAll() async throws {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 20_000_000
        let assets = [video("v1"), photo("p1"), photo("p2", size: 60_000_000)]
        let harness = makeHarness(assets: assets, spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        flow.fastMode = true
        #expect(flow.canCompressAll)

        flow.compressAll()
        #expect(flow.isCompressingAny)
        #expect(flow.compressingIDs.count == 3)
        #expect(!flow.canCommitReplacements, "the commit waits for the queue")
        await waitUntil { !flow.isCompressingAny }

        #expect(spy.compressCallCount == 3)
        #expect(spy.maxActiveCompressions == 1)
        #expect(flow.replaceMarks.isEmpty, "no per-item Replace marks in fast mode")
        #expect(flow.markedReplacementCount == 3)
        #expect(flow.canCommitReplacements)
        for asset in assets {
            #expect(flow.isPendingVerification(asset))
        }
        #expect(spy.createdContexts.isEmpty)

        await flow.requestCommit()

        #expect(flow.phase == .report)
        #expect(spy.createdContexts.count == 3)
        #expect(flow.lastCommit?.replacedCount == 3)
        #expect(flow.markedReplacementCount == 0)
        #expect(flow.markedReplacementSavedBytes == 0)
        #expect(flow.compressingIDs.isEmpty)
        #expect(flow.replaceMarks.isEmpty)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        for oldID in ["v1", "p1", "p2"] {
            #expect(flow.report?.assets.contains { $0.localIdentifier == oldID } == false)
        }
    }

    @Test func fastModeCompressAllSkipsKeptUnplannedLivePhotosAndFailedItems() async throws {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 10_000_000
        let assets = [video("v1"), photo("p1"), livePhoto("l1")]
        let harness = makeHarness(assets: assets, spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        flow.focus(on: photo("p1"))
        flow.keepFocused()
        #expect(flow.isKept(photo("p1")))
        flow.fastMode = true
        #expect(flow.canCompressAll)

        flow.compressAll()
        await waitUntil { !flow.isCompressingAny }

        #expect(spy.compressCallCount == 1, "only the plain video is encoded")
        #expect(flow.isPendingVerification(video("v1")))
        #expect(!flow.isPendingVerification(photo("p1")))
        #expect(!flow.isPendingVerification(livePhoto("l1")))
        #expect(flow.markedReplacementCount == 1)
        #expect(!flow.canCompressAll, "nothing compressible is left")
    }

    @Test func fastModeStillDisclosesEditedItemsBeforeCommittingAll() async throws {
        let spy = ReplacementSpy()
        let assets = [video("v1", edited: true), photo("p1")]
        let harness = makeHarness(assets: assets, spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        flow.fastMode = true
        flow.compressAll()
        await waitUntil { !flow.isCompressingAny }
        #expect(flow.markedReplacementCount == 2)

        await flow.requestCommit()

        #expect(flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(spy.createdContexts.isEmpty)
        #expect(flow.editedDisclosureItems.map(\.localIdentifier) == ["v1"])

        await flow.confirmEditedDisclosureAndCommit()

        #expect(flow.lastCommit?.replacedCount == 2)
        #expect(spy.createdContexts.count == 2)
    }

    @Test func turningFastModeOffDropsImplicitReplacementWithoutDiscardingCopies() async throws {
        let spy = ReplacementSpy()
        let assets = [video("v1"), photo("p1")]
        let harness = makeHarness(assets: assets, spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        flow.fastMode = true
        flow.compressAll()
        await waitUntil { !flow.isCompressingAny }
        #expect(flow.markedReplacementCount == 2)
        #expect(flow.canCommitReplacements)

        flow.fastMode = false

        #expect(flow.markedReplacementCount == 0, "explicit marks are required again")
        #expect(!flow.canCommitReplacements)
        #expect(flow.isPendingVerification(video("v1")), "staged copies stay cached")
        #expect(stagedNames(harness.stagingRoot).count == 2)
        #expect(spy.createdContexts.isEmpty)
    }

    @Test func stopAllCompressionsClearsTheQueueBeforeAnythingEncodes() async throws {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 50_000_000
        let assets = [video("v1"), photo("p1")]
        let harness = makeHarness(assets: assets, spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        flow.fastMode = true
        flow.compressAll()
        #expect(flow.compressingIDs.count == 2)

        flow.stopAllCompressions()

        #expect(!flow.isCompressingAny)
        try? await Task.sleep(nanoseconds: 60_000_000)
        #expect(spy.compressCallCount == 0)
        #expect(flow.markedReplacementCount == 0)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
    }
}
