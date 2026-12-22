import Foundation
import Testing
@testable import ShrinkersCore

@Suite struct VideoDownscaleTests {
    @Test func targets4KAndLargerOnly() {
        let on = EncodingOverrides(downscale4KTo1080p: true)
        #expect(VideoDownscale.displayTarget(
            width: 3840, height: 2160, preset: .max, overrides: on
        ) == PixelDimensions(width: 1920, height: 1080))
        #expect(VideoDownscale.displayTarget(
            width: 2160, height: 3840, preset: .max, overrides: on
        ) == PixelDimensions(width: 1080, height: 1920))
        #expect(VideoDownscale.displayTarget(
            width: 4096, height: 2160, preset: .max, overrides: on
        ) == PixelDimensions(width: 1920, height: 1012))
        #expect(VideoDownscale.displayTarget(
            width: 4096, height: 3072, preset: .max, overrides: on
        ) == PixelDimensions(width: 1440, height: 1080))
        #expect(VideoDownscale.displayTarget(
            width: 2880, height: 1620, preset: .max, overrides: on
        ) == nil)

        // Only Smallest files honors the toggle; off by default.
        #expect(VideoDownscale.displayTarget(
            width: 3840, height: 2160, preset: .balanced, overrides: on
        ) == nil)
        #expect(VideoDownscale.displayTarget(
            width: 3840, height: 2160, preset: .max, overrides: .none
        ) == nil)
    }

    @Test func estimatorUsesDownscaledPixelsOnlyForSmallest() {
        let video = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 10, byteSize: 200_000_000
        )
        let on = EncodingOverrides(downscale4KTo1080p: true)
        let normal = SavingsEstimator.projectedByteSize(for: video, preset: .max)!
        let downscaled = SavingsEstimator.projectedByteSize(
            for: video, preset: .max, overrides: on
        )!
        let pixels = 1920.0 * 1080.0
        let videoBits = pixels * 30.0 * 0.014
        let totalBits = (videoBits + 192_000.0) * 10.0
        let expected = Int64((totalBits / 8.0).rounded())
        #expect(downscaled == expected)
        #expect(downscaled < normal)
        #expect(SavingsEstimator.projectedByteSize(
            for: video, preset: .balanced, overrides: on
        ) == SavingsEstimator.projectedByteSize(for: video, preset: .balanced))
    }

    @Test func overridesPersistAndDecodeTheDownscaleFlag() throws {
        let on = EncodingOverrides(downscale4KTo1080p: true)
        #expect(!on.isDefault)
        #expect(on.resolvedDownscale4KTo1080p(for: .max))
        #expect(!on.resolvedDownscale4KTo1080p(for: .balanced))
        #expect(!EncodingOverrides.none.resolvedDownscale4KTo1080p(for: .max))

        let data = try JSONEncoder().encode(on)
        let decoded = try JSONDecoder().decode(EncodingOverrides.self, from: data)
        #expect(decoded == on)
        #expect(decoded.downscale4KTo1080p)
        let old = try JSONDecoder().decode(
            EncodingOverrides.self, from: Data(#"{"photoQuality":0.7}"#.utf8)
        )
        #expect(!old.downscale4KTo1080p)
    }

    @Test func verificationAcceptsOnlyThePlannedDimensions() {
        let original = MediaFacts(
            duration: 10, pixelWidth: 3840, pixelHeight: 2160,
            byteSize: 200_000_000, hasAudio: false
        )
        let copy = MediaFacts(
            duration: 10, pixelWidth: 1920, pixelHeight: 1080,
            byteSize: 20_000_000, hasAudio: false
        )
        let expected = PixelDimensions(width: 1920, height: 1080)
        #expect(VerificationRules.failures(
            kind: .video, original: original, copy: copy,
            expectedDimensions: expected
        ).isEmpty)
        #expect(VerificationRules.failures(
            kind: .video, original: original, copy: copy
        ) == [.dimensionMismatch(
            originalWidth: 3840, originalHeight: 2160,
            copyWidth: 1920, copyHeight: 1080
        )])
        let wrong = MediaFacts(
            duration: 10, pixelWidth: 1280, pixelHeight: 720,
            byteSize: 20_000_000, hasAudio: false
        )
        #expect(VerificationRules.failures(
            kind: .video, original: original, copy: wrong,
            expectedDimensions: expected
        ) == [.dimensionMismatch(
            originalWidth: 1920, originalHeight: 1080,
            copyWidth: 1280, copyHeight: 720
        )])
    }

    @Test func pipelinePassesTheDownscalePlanToVerification() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-downscale-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let pipeline = ReplacementPipeline(services: spy.makeServices(history: history, stagingRoot: staging))
        let video = AssetSnapshot(
            localIdentifier: "v4k", pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 60, byteSize: 200_000_000,
            uniformTypeIdentifier: "public.quicktime-movie"
        )

        let outcome = await pipeline.prepareDraft(
            asset: video, preset: .max,
            overrides: EncodingOverrides(downscale4KTo1080p: true),
            photoFormat: .heic,
            estimatedSavingsBytes: 150_000_000, stagingDirectory: staging
        )
        guard case .drafted(let draft) = outcome else {
            Issue.record("Expected a draft")
            return
        }
        #expect(draft.downscales4KTo1080p)
        let verified = await pipeline.verify(draft)
        guard case .prepared(let item) = verified else {
            Issue.record("Expected a verified item")
            return
        }
        #expect(item.copyFacts?.pixelWidth == 1920)
        #expect(item.copyFacts?.pixelHeight == 1080)
        #expect(spy.verifyDownscaleFlags == [true])
    }
}
