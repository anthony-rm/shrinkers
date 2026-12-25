import Foundation
import Testing
@testable import ShrinkersCore

/// The single-stage review: Compress stages a verified copy, Replace marks it,
/// Keep is persistent memory, and one commit replaces every marked original.
@MainActor
@Suite struct ReviewStageTests {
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

    private func makeHarness(
        assets: [AssetSnapshot],
        spy: ReplacementSpy? = nil,
        sessionStore: ReviewSessionStore? = nil,
        settingsStore: CompressionSettingsStore? = nil
    ) -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-review-\(UUID().uuidString)", isDirectory: true)
        let spy = spy ?? ReplacementSpy()
        if spy.verificationCopyBytes == 0 { spy.verificationCopyBytes = 20_000_000 }
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(history: history, stagingRoot: stagingRoot)
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader(assets),
            services: services,
            sessionStore: sessionStore,
            settingsStore: settingsStore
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

    @Test func compressStagesAVerifiedCopyThenCommitReplacesInPlace() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        #expect(flow.focusedAsset?.localIdentifier == "v1")
        #expect(flow.canCompressFocused)
        #expect(!flow.canReplaceFocused, "Replace needs a verified copy first")

        await flow.compressFocused()

        #expect(flow.phase == .report)
        #expect(!flow.isCompressingFocused)
        let prepared = try #require(flow.focusedPreview)
        #expect(prepared.asset.localIdentifier == "v1")
        #expect(FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(FileManager.default.fileExists(atPath: prepared.original.url.path))
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(try harness.history.entries().isEmpty)
        #expect(flow.canReplaceFocused)
        #expect(flow.markedReplacementCount == 0)

        flow.markFocusedForReplacement()

        #expect(flow.isReplaceMarked(flow.report!.assets.first { $0.localIdentifier == "v1" }!))
        #expect(flow.markedReplacementCount == 1)
        #expect(flow.markedReplacementSavedBytes == 180_000_000)
        #expect(flow.focusedAsset?.localIdentifier == "p1", "deciding advances to the next undecided item")
        #expect(flow.focusedPreview == nil)

        await flow.requestCommit()

        #expect(flow.phase == .report)
        #expect(harness.spy.createdContexts.count == 1)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"]])
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .replaced)
        #expect(entries.first?.assetIdentifier == "v1")
        let updated = try #require(flow.report?.assets.first(where: { $0.localIdentifier == "copy-1" }))
        #expect(updated.byteSize == 20_000_000)
        #expect(updated.hasAdjustments == false)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "v1" }) == false)
        #expect(flow.isKept(updated), "a replacement copy is kept so future scans skip it")
        #expect(flow.replaceMarks.isEmpty)
        #expect(flow.lastCommit?.replacedCount == 1)
        #expect(flow.lastCommit?.freedBytes == 180_000_000)
        #expect(flow.lastCommit?.failedCount == 0)
        #expect(flow.focusedAsset?.localIdentifier == "p1", "focus moves to the next undecided item")
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: prepared.copyURL.path))

        flow.dismissCommitNotice()
        #expect(flow.lastCommit == nil)
    }

    @Test func keepNeedsNoEncodingIsPersistentAndLogsImmediately() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-keep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReviewSessionStore(fileURL: root.appendingPathComponent("ReviewSession.json"))
        let assets = [video("v1"), photo("p1")]
        let harness = makeHarness(assets: assets, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        #expect(flow.focusedAsset?.localIdentifier == "v1", "largest-first walk")

        flow.focus(on: photo("p1"))
        let photoAsset = try #require(flow.focusedAsset)
        flow.keepFocused()

        #expect(flow.isKept(photoAsset))
        #expect(flow.keptIdentifiers.contains("p1"))
        #expect(harness.spy.exportCallCount == 0)
        #expect(harness.spy.compressCallCount == 0)
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
        #expect(entries.first?.assetIdentifier == "p1")
        #expect(entries.first?.reason == "Kept.")
        #expect(flow.listedAssets.map(\.localIdentifier) == ["v1"], "kept items leave the walk")
        #expect(flow.focusedAsset?.localIdentifier == "v1", "deciding advances to the next undecided item")

        flow.showsKept = true
        #expect(flow.listedAssets.map(\.localIdentifier) == ["v1", "p1"])

        // Keeps survive a new flow on the same store and a different preset.
        let second = makeHarness(assets: assets, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: second.root) }
        await second.flow.requestAccessThenScan()
        #expect(second.flow.isKept(assets[1]))
        #expect(second.flow.listedAssets.map(\.localIdentifier) == ["v1"])
        second.flow.preset = .max
        #expect(second.flow.isKept(assets[1]), "keeps are preset-independent")

        // Un-keeping returns the item to the walk with nothing to discard.
        second.flow.unkeep(assets[1])
        #expect(!second.flow.isKept(assets[1]))
        #expect(second.flow.listedAssets.map(\.localIdentifier) == ["v1", "p1"])
        #expect(second.flow.focusedAsset?.localIdentifier == "p1")
        #expect(stagedNames(second.stagingRoot).isEmpty)
        #expect(store.load()?.keptIdentifiers == [])
    }

    @Test func stagedCopiesStayCachedAcrossFocusMovesUntilKeep() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        let first = try #require(flow.focusedPreview)
        #expect(stagedNames(harness.stagingRoot).count == 1)

        // Moving focus away does not throw the encoded copy away.
        flow.focus(on: photo("p1"))
        #expect(flow.focusedPreview == nil)
        #expect(FileManager.default.fileExists(atPath: first.copyURL.path))
        #expect(flow.canCompressFocused)

        await flow.compressFocused()
        let second = try #require(flow.focusedPreview)
        #expect(second.asset.localIdentifier == "p1")
        #expect(stagedNames(harness.stagingRoot).count == 2)
        #expect(harness.spy.createdContexts.isEmpty)

        // Revisiting an undecided item shows its cached comparison instantly.
        flow.focus(on: video("v1"))
        #expect(flow.focusedPreview?.asset.localIdentifier == "v1")
        #expect(flow.focusedPreview?.copyBytes == first.copyBytes)
        #expect(harness.spy.compressCallCount == 2)
        #expect(!flow.canCompressFocused, "a cached copy needs no re-encode")

        // Pressing Compress again leaves the cached item alone.
        await flow.compressFocused()
        #expect(harness.spy.compressCallCount == 2)
        #expect(flow.focusedPreview != nil)

        // Keep is the decision that discards the cached copy; the next item's
        // cache is still there.
        flow.keepFocused()
        #expect(!FileManager.default.fileExists(atPath: first.copyURL.path))
        #expect(stagedNames(harness.stagingRoot).count == 1)
        #expect(flow.focusedAsset?.localIdentifier == "p1")
        #expect(flow.focusedPreview?.asset.localIdentifier == "p1")

        flow.keepFocused()
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(flow.focusedPreview == nil)

        // An un-kept item comes back without a copy and encodes on demand.
        flow.unkeep(video("v1"))
        #expect(flow.focusedAsset?.localIdentifier == "v1")
        #expect(flow.focusedPreview == nil)
        #expect(flow.canCompressFocused)
        await flow.compressFocused()
        #expect(flow.focusedPreview != nil)
        #expect(harness.spy.compressCallCount == 3)
    }

    @Test func comparisonStyleIsPresentationalAndPersists() async throws {
        let suite = "shrinkers-comparison-style-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CompressionSettingsStore(defaults: defaults)
        let harness = makeHarness(assets: [video("v1"), photo("p1")], settingsStore: store)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        #expect(flow.comparisonStyle == .wipe)
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        flow.focus(on: video("v1"))

        flow.comparisonStyle = .sideBySide

        #expect(flow.comparisonStyle == .sideBySide)
        #expect(flow.focusedPreview?.asset.localIdentifier == "v1", "changing the style keeps staged copies")
        #expect(flow.isReplaceMarked(video("v1")), "changing the style keeps Replace marks")
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(store.load().comparisonStyle == .sideBySide)

        let second = makeHarness(assets: [video("v1"), photo("p1")], settingsStore: store)
        defer { try? FileManager.default.removeItem(at: second.root) }
        #expect(second.flow.comparisonStyle == .sideBySide)

        second.flow.resetCompressionSettings()
        #expect(second.flow.comparisonStyle == .sideBySide, "reset only touches compression settings")
    }

    @Test func parameterChangesKeepCachedCopiesAndReplaceMarks() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        let prepared = try #require(flow.focusedPreview)
        flow.markFocusedForReplacement()
        #expect(flow.focusedAsset?.localIdentifier == "p1")
        flow.keepFocused()
        #expect(flow.isKept(photo("p1")))

        flow.preset = .max

        #expect(flow.replaceMarks == ["v1"], "Replace marks survive a parameter change")
        #expect(flow.keptIdentifiers.contains("p1"), "Keep marks survive a parameter change")
        #expect(flow.variants.isEmpty)
        #expect(FileManager.default.fileExists(atPath: prepared.copyURL.path))
        #expect(stagedNames(harness.stagingRoot).count == 1)
        #expect(harness.spy.createdContexts.isEmpty)

        flow.focus(on: video("v1"))
        #expect(flow.focusedPreview?.asset.localIdentifier == "v1",
                "the cached comparison still shows after the parameter change")
        #expect(flow.canCompressFocused, "a copy from the old parameters can be re-encoded")

        await flow.compressFocused()
        #expect(harness.spy.compressCallCount == 2)
        #expect(flow.focusedPreview != nil)
        #expect(!flow.canCompressFocused, "the fresh copy matches the current parameters")
        #expect(flow.replaceMarks.isEmpty, "re-encoding puts the item back under review")
        #expect(stagedNames(harness.stagingRoot).count == 1)

        flow.photoFormat = .jpeg
        #expect(flow.focusedPreview != nil, "a format change keeps the cached copy")
        #expect(flow.canCompressFocused)
    }

    @Test func editedMarkedItemsStopForOneDisclosureBeforeTheCommit() async throws {
        let harness = makeHarness(assets: [video("v1", edited: true), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.focusedAsset?.localIdentifier == "p1")
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.markedReplacementCount == 2)
        #expect(flow.markedEditedCount == 1)

        await flow.requestCommit()

        #expect(flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(flow.run == nil)
        #expect(flow.editedDisclosureItems.map(\.localIdentifier) == ["v1"])
        #expect(harness.spy.createdContexts.isEmpty)

        flow.cancelEditedDisclosure()
        #expect(!flow.editedDisclosurePresented)
        #expect(flow.markedReplacementCount == 2)
        #expect(harness.spy.createdContexts.isEmpty)

        await flow.requestCommit()
        #expect(flow.editedDisclosurePresented)
        await flow.confirmEditedDisclosureAndCommit()

        #expect(!flow.editedDisclosurePresented)
        #expect(flow.phase == .report)
        #expect(flow.lastCommit?.replacedCount == 2)
        #expect(harness.spy.deletedIdentifierBatches == [["v1"], ["p1"]])
    }

    @Test func failedCompressionShowsTheReasonDisablesReplaceAndFocusSkipsIt() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.spy.verificationFailures = [.notSmaller(originalBytes: 200_000_000, copyBytes: 20_000_000)]
        let flow = harness.flow
        await flow.requestAccessThenScan()

        await flow.compressFocused()

        #expect(flow.phase == .report)
        #expect(flow.focusedPreview == nil)
        #expect(!flow.isCompressingFocused)
        let reason = try #require(flow.focusedPreviewFailure)
        #expect(reason.contains("Verification failed"))
        #expect(flow.failureReason(for: video("v1")) == reason)
        #expect(!flow.canReplaceFocused)
        flow.markFocusedForReplacement()
        #expect(flow.markedReplacementCount == 0)
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
        #expect(flow.report?.assets.map(\.localIdentifier) == ["v1", "p1"])

        // Focus skips the failed item on the next arrow move.
        flow.focusNext()
        #expect(flow.focusedAsset?.localIdentifier == "p1")
        flow.focusPrevious()
        #expect(flow.focusedAsset?.localIdentifier == "p1", "the failed item is skipped")

        // Retrying under a working verifier clears the failure and stages it.
        harness.spy.verificationFailures = []
        flow.focus(on: video("v1"))
        #expect(flow.focusedPreviewFailure != nil)
        await flow.compressFocused()
        #expect(flow.focusedPreview != nil)
        #expect(flow.focusedPreviewFailure == nil)
        #expect(flow.failureReason(for: video("v1")) == nil)
        #expect(flow.canReplaceFocused)
    }

    @Test func commitFailureKeepsOriginalReportsReasonAndContinues() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        harness.spy.deleteOutcome = DeletionOutcome(deleted: ["p1"], failed: ["v1": "No access."])

        await flow.requestCommit()

        #expect(flow.phase == .report)
        #expect(flow.lastCommit?.replacedCount == 1)
        #expect(flow.lastCommit?.failedCount == 1)
        #expect(flow.lastCommit?.freedBytes == 60_000_000)
        let failure = try #require(flow.failureReason(for: video("v1")))
        #expect(failure.contains("No access."))
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "v1" }) == true)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "copy-2" }) == true)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "copy-1" }) == false)
        #expect(flow.replaceMarks.isEmpty)
        #expect(flow.keptIdentifiers == ["copy-2"])
        #expect(stagedNames(harness.stagingRoot).isEmpty)
    }

    @Test func stopCommitFinishesCurrentItemOnlyAndKeepsRemainingMarks() async throws {
        let spy = ReplacementSpy()
        spy.deleteDelayNanoseconds = 150_000_000
        let harness = makeHarness(assets: [video("v1"), photo("p1")], spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        #expect(flow.markedReplacementCount == 2)

        let task = Task { await flow.requestCommit() }
        var spins = 0
        while flow.phase != .compressing && spins < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            spins += 1
        }
        #expect(flow.phase == .compressing)
        flow.stopCommit()
        #expect(flow.isStopping)
        await task.value

        #expect(flow.phase == .report)
        #expect(flow.lastCommit?.replacedCount == 1)
        #expect(spy.deletedIdentifierBatches == [["v1"]])
        #expect(flow.isReplaceMarked(photo("p1")), "the stopped item stays marked")
        #expect(flow.markedReplacementCount == 1)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "copy-1" }) == true)
        #expect(flow.report?.assets.contains(where: { $0.localIdentifier == "p1" }) == true)

        // The user keeps reviewing and commits again.
        await flow.requestCommit()
        #expect(flow.lastCommit?.replacedCount == 1)
        #expect(flow.markedReplacementCount == 0)
        #expect(spy.deletedIdentifierBatches == [["v1"], ["p1"]])
    }

    @Test func rescanClearsStagedWorkButKeepsTheKeepMemory() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        await flow.compressFocused()
        flow.markFocusedForReplacement()
        flow.keepFocused()
        #expect(flow.isKept(photo("p1")))
        #expect(flow.isReplaceMarked(video("v1")))

        await flow.rescan()

        #expect(flow.phase == .report)
        #expect(flow.isKept(photo("p1")))
        #expect(flow.replaceMarks.isEmpty)
        #expect(flow.variants.isEmpty)
        #expect(flow.focusedPreview == nil)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(flow.focusedAsset?.localIdentifier == "v1")
    }

    @Test func fullScreenPresentationOpensOnlyWhenAComparisonIsStaged() async throws {
        let harness = makeHarness(assets: [video("v1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        #expect(!flow.canOpenFullScreenComparison)
        flow.openFullScreenComparison()
        #expect(!flow.fullScreenPresented)

        await flow.compressFocused()
        #expect(flow.canOpenFullScreenComparison)
        flow.openFullScreenComparison()
        #expect(flow.fullScreenPresented)
        flow.toggleFullScreenComparison()
        #expect(!flow.fullScreenPresented)
        flow.toggleFullScreenComparison()
        #expect(flow.fullScreenPresented)

        // A rescan leaves full screen with the presentation.
        await flow.rescan()
        #expect(!flow.fullScreenPresented)

        flow.keepFocused()
        #expect(!flow.canOpenFullScreenComparison)
        #expect(!flow.fullScreenPresented)
    }

    @Test func stopFocusedCompressionLeavesTheOriginalPreview() async throws {
        let spy = ReplacementSpy()
        spy.compressDelayNanoseconds = 120_000_000
        let harness = makeHarness(assets: [video("v1")], spy: spy)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()

        let task = Task { await flow.compressFocused() }
        var spins = 0
        while spy.compressCallCount == 0 && spins < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            spins += 1
        }
        #expect(flow.isCompressingFocused)
        flow.stopFocusedCompression()
        #expect(!flow.isCompressingFocused)
        await task.value

        #expect(flow.focusedPreview == nil)
        #expect(flow.focusedPreviewFailure == nil)
        #expect(stagedNames(harness.stagingRoot).isEmpty)
        #expect(spy.createdContexts.isEmpty)
    }

    @Test func keptItemsLeaveTheSavingsEstimateAndKindTotals() async throws {
        let harness = makeHarness(assets: [video("v1"), photo("p1")])
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        #expect(flow.estimate?.shrinkableCount == 2)
        #expect(flow.totals(for: .video).count == 1)
        #expect(flow.totals(for: .photo).count == 1)
        #expect(!flow.isEverythingKept)

        flow.focus(on: photo("p1"))
        flow.keepFocused()

        #expect(flow.estimate?.shrinkableCount == 1, "a kept item is no longer suggested")
        #expect(flow.estimate?.savings(for: .photo) == 0)
        #expect(flow.totals(for: .video).count == 1)
        #expect(flow.totals(for: .photo).count == 0)
        #expect(flow.walkAssets.contains { $0.localIdentifier == "p1" }, "Show kept still reaches it")
        #expect(!flow.listedAssets.contains { $0.localIdentifier == "p1" })

        flow.focus(on: video("v1"))
        flow.keepFocused()

        #expect(flow.estimate?.shrinkableCount == 0)
        #expect(flow.estimate?.estimatedSavingsBytes == 0)
        #expect(flow.isEverythingKept)
    }

    @Test func notSmallerCopyIsRememberedAndNeverSuggestedAgain() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-not-smaller-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReviewSessionStore(fileURL: root.appendingPathComponent("ReviewSession.json"))
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 210_000_000
        spy.verificationFailures = [.notSmaller(originalBytes: 200_000_000, copyBytes: 210_000_000)]
        let assets = [video("v1", size: 200_000_000), photo("p1")]
        let harness = makeHarness(assets: assets, spy: spy, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let flow = harness.flow
        await flow.requestAccessThenScan()
        #expect(flow.focusedAsset?.localIdentifier == "v1")
        #expect(flow.estimate?.shrinkableCount == 2)

        await flow.compressFocused()

        #expect(!flow.isCompressingFocused)
        #expect(flow.focusedPreview == nil)
        #expect(flow.focusedPreviewFailure?.contains("isn't smaller") == true)
        #expect(flow.isKept(video("v1")), "the bigger copy keeps the original and joins the memory")
        #expect(flow.keptIdentifiers == ["v1"])
        #expect(flow.listedAssets.map(\.localIdentifier) == ["p1"])
        #expect(flow.estimate?.shrinkableCount == 1)
        #expect(flow.totals(for: .video).count == 0)
        #expect(store.load()?.keptIdentifiers == ["v1"])
        let entries = try harness.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .kept)
        #expect(entries.first?.reason?.contains("isn't smaller") == true)

        // A new flow on the same store never suggests the item again.
        let second = makeHarness(assets: assets, sessionStore: store)
        defer { try? FileManager.default.removeItem(at: second.root) }
        await second.flow.requestAccessThenScan()
        #expect(second.flow.listedAssets.map(\.localIdentifier) == ["p1"])
        #expect(second.flow.focusedAsset?.localIdentifier == "p1")
        #expect(second.flow.estimate?.shrinkableCount == 1)
        #expect(second.flow.totals(for: .video).count == 0)
    }
}
