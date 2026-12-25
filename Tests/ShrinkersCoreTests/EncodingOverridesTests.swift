import Foundation
import Testing
@testable import ShrinkersCore

@Suite struct EncodingOverridesTests {
    @Test func overridesResolveOnTopOfPresets() {
        let none = EncodingOverrides.none
        #expect(none.isDefault)
        #expect(none.resolvedVideoBitsPerPixel(for: .balanced) == 0.028)
        #expect(none.resolvedPhotoQuality(for: .balanced) == 0.80)
        #expect(none.resolvedKeyFrameIntervalSeconds() == 2)
        #expect(none.resolvedAudioBitrate() == 192_000)

        let custom = EncodingOverrides(
            videoBitsPerPixelPerFrame: 0.05,
            photoQuality: 0.4,
            keyFrameIntervalSeconds: 5,
            audioBitrate: 96_000,
            videoCodec: .h264
        )
        #expect(!custom.isDefault)
        #expect(custom.resolvedVideoBitsPerPixel(for: .max) == 0.05)
        #expect(custom.resolvedPhotoQuality(for: .keep4K) == 0.4)
        #expect(custom.resolvedKeyFrameIntervalSeconds() == 5)
        #expect(custom.resolvedAudioBitrate() == 96_000)

        // Out-of-range values are clamped rather than trusted.
        let extreme = EncodingOverrides(
            videoBitsPerPixelPerFrame: 9, photoQuality: -1,
            keyFrameIntervalSeconds: 100, audioBitrate: 1
        )
        #expect(extreme.resolvedVideoBitsPerPixel(for: .balanced) == 0.12)
        #expect(extreme.resolvedPhotoQuality(for: .balanced) == 0.1)
        #expect(extreme.resolvedKeyFrameIntervalSeconds() == 10)
        #expect(extreme.resolvedAudioBitrate() == 64_000)
    }

    @Test func overridesChangeEstimatesAndTargets() {
        let video = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 10, byteSize: 200_000_000
        )
        let balanced = SavingsEstimator.projectedByteSize(for: video, preset: .balanced)!
        let keep4K = SavingsEstimator.projectedByteSize(for: video, preset: .keep4K)!
        #expect(balanced == 8_949_120)
        #expect(keep4K == 15_792_000)

        // A custom bits-per-pixel delivers the keep4K estimate while the
        // preset still reads "balanced".
        let custom = EncodingOverrides(videoBitsPerPixelPerFrame: 0.050)
        #expect(SavingsEstimator.projectedByteSize(
            for: video, preset: .balanced, overrides: custom
        ) == keep4K)
        #expect(SavingsEstimator.estimatedSavings(
            for: video, preset: .balanced, overrides: custom
        ) == 200_000_000 - keep4K)

        // Audio bitrate override adds exactly its delta for the duration.
        let audio = EncodingOverrides(audioBitrate: 64_000)
        let withAudio = SavingsEstimator.projectedByteSize(
            for: video, preset: .balanced, overrides: audio
        )!
        let audioDelta = Double(192_000 - 64_000) * 10 / 8
        #expect(Double(balanced) - Double(withAudio) == audioDelta)

        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 20_000_000, uniformTypeIdentifier: "public.heic"
        )
        let defaultPhoto = SavingsEstimator.projectedByteSize(for: photo, preset: .balanced)!
        let lowQuality = EncodingOverrides(photoQuality: 0.4)
        let lowPhoto = SavingsEstimator.projectedByteSize(
            for: photo, preset: .balanced, overrides: lowQuality
        )!
        #expect(lowPhoto < defaultPhoto)
        #expect(lowPhoto == defaultPhoto / 2)

        #expect(EncodingTargets.videoBitrate(
            preset: .balanced, pixelWidth: 3840, pixelHeight: 2160,
            framesPerSecond: 30, overrides: custom
        ) == EncodingTargets.videoBitrate(
            preset: .keep4K, pixelWidth: 3840, pixelHeight: 2160, framesPerSecond: 30
        ))
        #expect(EncodingTargets.photoQuality(preset: .balanced, overrides: lowQuality) == 0.4)
    }

    @Test func overridesChangeSelectionAndReportEstimate() {
        // 4 MB photo: balanced projects ~1.7 MB (shrinks), but a very low
        // estimate threshold below the projection should be rejected.
        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 4_000_000, uniformTypeIdentifier: "public.heic"
        )
        let report = ScanReport(assets: [photo])
        #expect(SelectionRules.selectedIdentifiers(
            in: report, preset: .balanced, minimumBytes: 1_000_000
        ) == ["p"])
        // Higher bitrate than the original size makes the copy not smaller.
        let huge = EncodingOverrides(photoQuality: 1.0)
        let hugeEstimate = report.estimate(for: .balanced, overrides: huge)
        let defaultEstimate = report.estimate(for: .balanced)
        // Higher photo quality means a bigger copy, so less estimated savings.
        #expect(hugeEstimate.estimatedSavingsBytes < defaultEstimate.estimatedSavingsBytes)
        #expect(defaultEstimate.estimatedSavingsBytes > 0)
        #expect(SelectionRules.estimatedSavings(
            in: report, identifiers: ["p"], preset: .balanced, overrides: huge
        ) == hugeEstimate.estimatedSavingsBytes)
    }

    @Test func settingsStoreRoundTripsAndFallsBackSafely() {
        let suite = "shrinkers-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CompressionSettingsStore(defaults: defaults, key: "settings")

        #expect(store.load() == CompressionSettings())

        let settings = CompressionSettings(
            overrides: EncodingOverrides(
                videoBitsPerPixelPerFrame: 0.02, photoQuality: 0.7,
                keyFrameIntervalSeconds: 4, audioBitrate: 128_000, videoCodec: .h264
            ),
            photoFormat: .heic,
            comparisonStyle: .sideBySide
        )
        store.save(settings)
        let loaded = store.load()
        #expect(loaded == settings)
        #expect(loaded.overrides.videoCodec == .h264)
        #expect(loaded.photoFormat == .heic)
        #expect(loaded.comparisonStyle == .sideBySide)

        defaults.set(Data("not json".utf8), forKey: "settings")
        #expect(store.load() == CompressionSettings())

        store.save(settings)
        store.reset()
        #expect(store.load() == CompressionSettings())
    }

    @Test func settingsIgnoreRetiredAutoReplaceAndConcurrencyKeys() throws {
        let legacy = Data(
            #"{"overrides":{"videoCodec":"hevc"},"autoReplaceAfterCompression":true,"maxConcurrentCompressions":3}"#.utf8
        )
        let settings = try JSONDecoder().decode(CompressionSettings.self, from: legacy)
        #expect(settings.photoFormat == .matchOriginal)
        #expect(settings.overrides.isDefault)
        #expect(settings.comparisonStyle == .wipe, "settings saved before the style picker use the moving bar")
    }

    @Test func overridesDecodeWhenKeysAreMissing() throws {
        let json = Data(#"{"photoQuality":0.55}"#.utf8)
        let overrides = try JSONDecoder().decode(EncodingOverrides.self, from: json)
        #expect(overrides.videoBitsPerPixelPerFrame == nil)
        #expect(overrides.photoQuality == 0.55)
        #expect(overrides.videoCodec == .hevc)
        #expect(overrides.audioBitrate == nil)
        #expect(!overrides.isDefault)
    }
}
