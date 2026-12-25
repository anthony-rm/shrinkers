import Foundation
import Testing
@testable import ShrinkersCore

@MainActor
@Suite struct VideoTrimTests {
    private let video = AssetSnapshot(
        localIdentifier: "vid", creationDate: Date(timeIntervalSince1970: 1_700_000_000),
        pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 10,
        byteSize: 200_000_000, uniformTypeIdentifier: "public.quicktime-movie"
    )

    @Test func resolvesAndClampsTrimRanges() {
        let exact = TrimRange(start: 2, duration: 3).resolved(forTotalDuration: 10)
        #expect(exact == TrimRange(start: 2, duration: 3))

        let pastEnd = TrimRange(start: 8, duration: 5).resolved(forTotalDuration: 10)
        #expect(pastEnd == TrimRange(start: 8, duration: 2))

        // The requested interval is intersected with the source timeline.
        let negativeStart = TrimRange(start: -3, duration: 4).resolved(forTotalDuration: 10)
        #expect(negativeStart == TrimRange(start: 0, duration: 1))

        let rounded = TrimRange(start: 1.23456, duration: 2.34567).resolved(forTotalDuration: 10)
        #expect(rounded == TrimRange(start: 1.235, duration: 2.346))

        // Too short, keeps everything, or the source is too short to trim.
        #expect(TrimRange(start: 1, duration: 0.4).resolved(forTotalDuration: 10) == nil)
        #expect(TrimRange(start: 0, duration: 10).resolved(forTotalDuration: 10) == nil)
        #expect(TrimRange(start: 0, duration: 4).resolved(forTotalDuration: 0.8) == nil)
        #expect(TrimRange(start: .nan, duration: 1).resolved(forTotalDuration: 10) == nil)
        #expect(TrimRange.isTrimmable(duration: 1))
        #expect(!TrimRange.isTrimmable(duration: 0.9))
    }

    @Test func trimsTheProjectedSizeAndSavings() {
        let full = SavingsEstimator.projectedByteSize(for: video, preset: .balanced)!
        let range = TrimRange(start: 2, duration: 3)
        let trimmed = SavingsEstimator.projectedByteSize(
            for: video, preset: .balanced, trimRange: range
        )!
        #expect(trimmed == Int64((Double(full) * 0.3).rounded()))
        #expect(SavingsEstimator.estimatedSavings(for: video, preset: .balanced)
            == video.knownByteSize! - full)
        #expect(SavingsEstimator.estimatedSavings(
            for: video, preset: .balanced, trimRange: range
        ) == video.knownByteSize! - trimmed)
        // An invalid range falls back to the full-video projection.
        let invalid = TrimRange(start: 0, duration: 10)
        #expect(SavingsEstimator.projectedByteSize(
            for: video, preset: .balanced, trimRange: invalid
        ) == full)
        // Photos can't be trimmed; the range is ignored in their projection.
        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 20_000_000, uniformTypeIdentifier: "public.heic"
        )
        #expect(SavingsEstimator.projectedByteSize(
            for: photo, preset: .balanced, trimRange: range
        ) == SavingsEstimator.projectedByteSize(for: photo, preset: .balanced))
    }

    @Test func verificationUsesTheTrimmedDurationWhenTold() {
        let original = MediaFacts(
            duration: 10, pixelWidth: 3840, pixelHeight: 2160,
            byteSize: 200_000_000, hasAudio: true
        )
        let copy = MediaFacts(
            duration: 3, pixelWidth: 3840, pixelHeight: 2160,
            byteSize: 40_000_000, hasAudio: true
        )
        let untrimmed = VerificationRules.failures(kind: .video, original: original, copy: copy)
        #expect(untrimmed.contains {
            if case .durationMismatch(original: 10, copy: 3) = $0 { return true }
            return false
        })
        let accepted = VerificationRules.failures(
            kind: .video, original: original, copy: copy, expectedDuration: 3
        )
        #expect(accepted.isEmpty)
        let wrongRange = VerificationRules.failures(
            kind: .video, original: original, copy: copy, expectedDuration: 5
        )
        #expect(wrongRange.contains {
            if case .durationMismatch(original: 5, copy: 3) = $0 { return true }
            return false
        })
    }

    private func makePipeline() -> (ReplacementPipeline, ReplacementSpy, URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-trim-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let services = spy.makeServices(
            history: HistoryLog(fileURL: root.appendingPathComponent("History.json")),
            stagingRoot: staging
        )
        return (ReplacementPipeline(services: services), spy, root, staging)
    }

    @Test func pipelineForwardsTheTrimRangeAndExpectedDuration() async {
        let (pipeline, spy, root, staging) = makePipeline()
        defer { try? FileManager.default.removeItem(at: root) }
        let range = TrimRange(start: 2, duration: 3)

        let outcome = await pipeline.prepareDraft(
            asset: video, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 100_000_000, stagingDirectory: staging,
            trimRange: range
        )
        guard case .drafted(let draft) = outcome else {
            Issue.record("Expected a trimmed draft")
            return
        }
        #expect(draft.trimRange == range)
        #expect(spy.compressTrimRanges.last == .some(range))

        let verified = await pipeline.verify(draft)
        guard case .prepared(let item) = verified else {
            Issue.record("Expected a prepared trimmed item")
            return
        }
        #expect(item.trimRange == range)
        #expect(spy.verifyExpectedDurations.last == .some(.some(3)))

        // Persisted items decode with or without the new trim field.
        let data = try? JSONEncoder().encode(item)
        let decoded = data.flatMap { try? JSONDecoder().decode(PreparedItem.self, from: $0) }
        #expect(decoded?.trimRange == range)
    }

    @Test func rejectsTrimRequestsThatAreNotValid() async {
        let (pipeline, spy, root, staging) = makePipeline()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 20_000_000, uniformTypeIdentifier: "public.heic"
        )
        let onPhoto = await pipeline.prepareDraft(
            asset: photo, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 1_000_000, stagingDirectory: staging,
            trimRange: TrimRange(start: 0, duration: 1)
        )
        guard case .kept(let photoResult) = onPhoto else {
            Issue.record("Photos must not be trimmed")
            return
        }
        #expect(photoResult.keptReason?.contains("Only videos") == true)

        let wholeVideo = await pipeline.prepareDraft(
            asset: video, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 1_000_000, stagingDirectory: staging,
            trimRange: TrimRange(start: 0, duration: 10)
        )
        guard case .kept = wholeVideo else {
            Issue.record("A trim must remove something")
            return
        }

        let livePhoto = AssetSnapshot(
            localIdentifier: "lp", pixelWidth: 4032, pixelHeight: 3024,
            duration: 2, byteSize: 5_000_000, uniformTypeIdentifier: "public.heic"
        )
        let onLive = await pipeline.prepareDraft(
            asset: livePhoto, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 1_000_000, stagingDirectory: staging,
            livePhotoPlan: LivePhotoPlan(action: .convertToStill, stillFrameTime: nil),
            trimRange: TrimRange(start: 0, duration: 1)
        )
        guard case .kept = onLive else {
            Issue.record("Live Photos must not be trimmed")
            return
        }
        #expect(spy.compressTrimRanges.isEmpty)
    }

    private struct GrantedAccess: LibraryAccess {
        func currentStatus() async -> LibraryAccessStatus { .granted }
        func requestAccess() async -> LibraryAccessStatus { .granted }
    }

    private final class FixedLoader: LibraryLoader, @unchecked Sendable {
        let assets: [AssetSnapshot]
        init(_ assets: [AssetSnapshot]) { self.assets = assets }
        func loadAll() async throws -> [AssetSnapshot] { assets }
    }

    private func makeFlow(assets: [AssetSnapshot]) -> (ShrinkersFlow, ReplacementSpy, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-trim-flow-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let flow = ShrinkersFlow(
            access: GrantedAccess(), loader: FixedLoader(assets),
            services: spy.makeServices(history: history, stagingRoot: staging)
        )
        return (flow, spy, root)
    }

    @Test func flowTrimsAFocusedRegularVideo() async throws {
        let videoAsset = AssetSnapshot(
            localIdentifier: "vid-1", pixelWidth: 3840, pixelHeight: 2160, isVideo: true,
            duration: 60, byteSize: 300_000_000, uniformTypeIdentifier: "public.quicktime-movie"
        )
        let (flow, spy, root) = makeFlow(assets: [videoAsset])
        defer { try? FileManager.default.removeItem(at: root) }
        await flow.requestAccessThenScan()
        #expect(flow.focusedAsset?.localIdentifier == "vid-1")
        #expect(flow.canTrimFocusedAsset)

        await flow.trimFocused(range: TrimRange(start: 5, duration: 10))
        let prepared = try #require(flow.focusedPreview)
        #expect(prepared.trimRange == TrimRange(start: 5, duration: 10))
        #expect(spy.compressTrimRanges == [TrimRange(start: 5, duration: 10)])
        #expect(spy.verifyExpectedDurations == [10])
        #expect(flow.variants["vid-1"]?.trimRange == TrimRange(start: 5, duration: 10))
        #expect(flow.canTrimFocusedAsset)

        // Choosing another range rewrites the planned output and re-encodes.
        await flow.trimFocused(range: TrimRange(start: 1, duration: 5))
        #expect(flow.focusedPreview?.trimRange == TrimRange(start: 1, duration: 5))
        #expect(spy.compressTrimRanges.count == 2)

        // A preset change keeps the staged copy and the variant; the copy is
        // now stale, so Compress can re-encode it with the new settings.
        flow.preset = .balanced
        #expect(flow.focusedPreview?.trimRange == TrimRange(start: 1, duration: 5))
        #expect(flow.variants["vid-1"]?.trimRange == TrimRange(start: 1, duration: 5))
        #expect(flow.canTrimFocusedAsset)
        #expect(flow.canCompressFocused)
        #expect(spy.compressTrimRanges.count == 2)
    }

    @Test func trimIsOnlyOfferedForRegularVideos() async throws {
        let photo = AssetSnapshot(
            localIdentifier: "photo", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 20_000_000, uniformTypeIdentifier: "public.heic"
        )
        let shortVideo = AssetSnapshot(
            localIdentifier: "short", pixelWidth: 640, pixelHeight: 360, isVideo: true,
            duration: 0.8, byteSize: 1_000_000, uniformTypeIdentifier: "public.quicktime-movie"
        )
        let live = AssetSnapshot(
            localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024, duration: 2,
            byteSize: 5_000_000, uniformTypeIdentifier: "public.heic"
        )
        for asset in [photo, shortVideo, live] {
            let (flow, spy, root) = makeFlow(assets: [asset])
            defer { try? FileManager.default.removeItem(at: root) }
            await flow.requestAccessThenScan()
            #expect(flow.focusedAsset?.localIdentifier == asset.localIdentifier)
            #expect(!flow.canTrimFocusedAsset)
            await flow.trimFocused(range: TrimRange(start: 0, duration: 0.5))
            #expect(flow.focusedPreview == nil)
            #expect(spy.compressTrimRanges.isEmpty)
        }
    }
}
