import Foundation
import Testing
@testable import ShrinkersCore

@Suite struct PhotoDownscaleTests {
    private let on = EncodingOverrides(downscalePhotosTo12MP: true)
    private let off = EncodingOverrides.none

    @Test func targetsOnlyPhotosAboveTwelveMegapixels() {
        // A 12 MP phone photo (4032×3024) is already at the target.
        #expect(PhotoDownscale.displayTarget(width: 4032, height: 3024, enabled: true) == nil)
        #expect(PhotoDownscale.displayTarget(width: 1920, height: 1080, enabled: true) == nil)

        // 48 MP 4:3 becomes 12 MP (4000×3000), same aspect ratio.
        #expect(
            PhotoDownscale.displayTarget(width: 8064, height: 6048, enabled: true)
                == PixelDimensions(width: 4000, height: 3000)
        )
        // Portrait keeps its orientation.
        #expect(
            PhotoDownscale.displayTarget(width: 6048, height: 8064, enabled: true)
                == PixelDimensions(width: 3000, height: 4000)
        )
        // A 16:9 48 MP frame also lands at ~12 MP.
        let wide = PhotoDownscale.displayTarget(width: 8064, height: 4536, enabled: true)
        #expect(wide != nil)
        let widePixels = Int64(wide!.width) * Int64(wide!.height)
        #expect(abs(widePixels - PhotoDownscale.maximumPixelCount) <= 12_000)

        // Off by default, and no target when disabled.
        #expect(PhotoDownscale.displayTarget(width: 8064, height: 6048, enabled: false) == nil)
        #expect(PhotoDownscale.displayTarget(width: 8064, height: 6048, preset: .max, overrides: off) == nil)
    }

    @Test func optInAppliesOnlyToSmallestFiles() {
        #expect(PhotoDownscale.displayTarget(width: 8064, height: 6048, preset: .max, overrides: on) != nil)
        #expect(PhotoDownscale.displayTarget(width: 8064, height: 6048, preset: .keep4K, overrides: on) == nil)
        #expect(PhotoDownscale.displayTarget(width: 8064, height: 6048, preset: .balanced, overrides: on) == nil)
        #expect(on.resolvedDownscalePhotos(for: .max))
        #expect(!on.resolvedDownscalePhotos(for: .balanced))
        #expect(off.isDefault)
        #expect(!on.isDefault)
    }

    @Test @MainActor func pipelineDraftCarriesTheResolvedPhotoOptIn() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-photo-downscale-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 10_000_000
        let pipeline = ReplacementPipeline(services: spy.makeServices(
            history: HistoryLog(fileURL: root.appendingPathComponent("History.json")),
            stagingRoot: staging
        ))
        let photo = AssetSnapshot(
            localIdentifier: "48mp", pixelWidth: 8064, pixelHeight: 6048,
            byteSize: 40_000_000, uniformTypeIdentifier: "public.heic"
        )
        let outcome = await pipeline.prepareDraft(
            asset: photo, preset: .max, overrides: on, photoFormat: .heic,
            estimatedSavingsBytes: 30_000_000, stagingDirectory: staging
        )
        guard case .drafted(let draft) = outcome else {
            Issue.record("Expected a draft")
            return
        }
        #expect(draft.photoDownscalesTo12MP)
        #expect(!draft.downscales4KTo1080p)

        let balanced = await pipeline.prepareDraft(
            asset: photo, preset: .balanced, overrides: on, photoFormat: .heic,
            estimatedSavingsBytes: 30_000_000, stagingDirectory: staging
        )
        guard case .drafted(let balancedDraft) = balanced else {
            Issue.record("Expected a draft")
            return
        }
        #expect(!balancedDraft.photoDownscalesTo12MP)
    }

    @Test func photoEstimateShrinksWithTheOptIn() {
        let photo = AssetSnapshot(
            localIdentifier: "48mp", pixelWidth: 8064, pixelHeight: 6048,
            byteSize: 40_000_000, uniformTypeIdentifier: "public.heic"
        )
        let kept = SavingsEstimator.projectedByteSize(for: photo, preset: .max, overrides: off)!
        let downscaled = SavingsEstimator.projectedByteSize(for: photo, preset: .max, overrides: on)!
        #expect(downscaled < kept)
        let expectedPixels = Double(4000 * 3000)
        let bitsPerPixel = on.resolvedPhotoBitsPerPixel(for: .max)
        #expect(downscaled == Int64((expectedPixels * bitsPerPixel / 8).rounded()))

        // Other presets ignore the opt-in, and a 12 MP photo is unaffected by it.
        #expect(SavingsEstimator.projectedByteSize(for: photo, preset: .balanced, overrides: on)
            == SavingsEstimator.projectedByteSize(for: photo, preset: .balanced, overrides: off))
        let phone = AssetSnapshot(
            localIdentifier: "12mp", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 3_000_000, uniformTypeIdentifier: "public.heic"
        )
        #expect(SavingsEstimator.projectedByteSize(for: phone, preset: .max, overrides: on)
            == SavingsEstimator.projectedByteSize(for: phone, preset: .max, overrides: off))
    }

    @Test func decodingOlderSettingsDefaultsTheOptInOff() throws {
        let legacy = #"{"videoCodec":"hevc","downscale4KTo1080p":true}"#
        let decoded = try JSONDecoder().decode(EncodingOverrides.self, from: Data(legacy.utf8))
        #expect(decoded.downscale4KTo1080p)
        #expect(!decoded.downscalePhotosTo12MP)
    }
}
