import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import ShrinkersCore
@testable import ShrinkersEncode

@Suite struct EncodePipelineTests {
    private func videoAsset(size: Int64, width: Int = 320, height: Int = 180, duration: TimeInterval = 2) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: "video-1",
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: width, pixelHeight: height,
            isVideo: true, duration: duration,
            byteSize: size,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: "public.quicktime-movie"
        )
    }

    private func photoAsset(size: Int64, typeIdentifier: String = "public.jpeg") -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: "photo-1",
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 1200, pixelHeight: 900,
            byteSize: size,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: typeIdentifier
        )
    }

    @Test func transcodesVideoToSmallerHEVCKeepingFactsAudioAndMetadata() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        let output = root.appendingPathComponent("copy.mov")
        try await MediaFixture.makeVideo(at: source, width: 320, height: 180, fps: 30, duration: 2,
                                         bitrate: 5_000_000, withAudio: true)
        let sourceSize = MediaFixture.fileSize(source)
        #expect(sourceSize > 0)

        let asset = videoAsset(size: sourceSize)
        let original = ExportedOriginal(url: source, kind: .video,
                                        uniformTypeIdentifier: "public.quicktime-movie", byteSize: sourceSize)
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .balanced, overrides: .none, photoFormat: .heic, outputURL: output
        )

        let copySize = MediaFixture.fileSize(output)
        #expect(copySize > 0)
        #expect(copySize < sourceSize)

        let sourceFacts = try await MediaProbe.videoFacts(at: source)
        let copyFacts = try await MediaProbe.videoFacts(at: output)
        #expect(copyFacts.pixelWidth == sourceFacts.pixelWidth)
        #expect(copyFacts.pixelHeight == sourceFacts.pixelHeight)
        #expect(abs(copyFacts.duration - sourceFacts.duration) <= VerificationRules.durationTolerance)
        #expect(sourceFacts.hasAudio)
        #expect(copyFacts.hasAudio)
        #expect(copyFacts.byteSize == copySize)

        let copyAsset = AVURLAsset(url: output)
        let track = try #require(try await copyAsset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC)

        let frames = try await MediaProbe.decodeVideoFully(at: output)
        #expect(frames >= 55)

        let verification = await MediaVerifier().verify(original: original, copyURL: output, kind: .video)
        #expect(verification.passed, "\(verification.readableReason)")
        #expect(verification.copy?.byteSize == copySize)
    }

    @Test func transcodePreservesRotationAndDisplayedDimensions() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("rotated.mov")
        let output = root.appendingPathComponent("copy.mov")
        try await MediaFixture.makeVideo(at: source, width: 320, height: 180, fps: 30, duration: 2,
                                         bitrate: 5_000_000, rotate: true, withAudio: false)
        let sourceSize = MediaFixture.fileSize(source)
        let sourceFacts = try await MediaProbe.videoFacts(at: source)
        #expect(sourceFacts.pixelWidth == 180)
        #expect(sourceFacts.pixelHeight == 320)

        let asset = videoAsset(size: sourceSize, width: 180, height: 320)
        let original = ExportedOriginal(url: source, kind: .video,
                                        uniformTypeIdentifier: "public.quicktime-movie", byteSize: sourceSize)
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .balanced, overrides: .none, photoFormat: .heic, outputURL: output
        )

        let copyFacts = try await MediaProbe.videoFacts(at: output)
        #expect(copyFacts.pixelWidth == sourceFacts.pixelWidth)
        #expect(copyFacts.pixelHeight == sourceFacts.pixelHeight)

        let verification = await MediaVerifier().verify(original: original, copyURL: output, kind: .video)
        #expect(verification.passed, "\(verification.readableReason)")
    }

    @Test func verifierRejectsMissingLargerAndCorruptVideoCopies() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        try await MediaFixture.makeVideo(at: source, duration: 1, bitrate: 1_500_000, withAudio: false)
        let sourceSize = MediaFixture.fileSize(source)
        let original = ExportedOriginal(url: source, kind: .video,
                                        uniformTypeIdentifier: "public.quicktime-movie", byteSize: sourceSize)

        let missing = await MediaVerifier().verify(
            original: original, copyURL: root.appendingPathComponent("nope.mov"), kind: .video
        )
        #expect(missing.failures == [.copyMissing])

        // A copy that is actually bigger than the original fails the smaller rule.
        let bigger = root.appendingPathComponent("bigger.mov")
        try await MediaFixture.makeVideo(at: bigger, duration: 2, bitrate: 8_000_000, withAudio: false)
        let biggerReport = await MediaVerifier().verify(original: original, copyURL: bigger, kind: .video)
        #expect(!biggerReport.passed)
        #expect(biggerReport.failures.contains {
            if case .notSmaller = $0 { return true }
            return false
        })

        // Garbage bytes fail the probe/decode gates instead of passing silently.
        let garbage = root.appendingPathComponent("garbage.mov")
        try Data(repeating: 0xAB, count: 4_096).write(to: garbage)
        let garbageReport = await MediaVerifier().verify(original: original, copyURL: garbage, kind: .video)
        #expect(!garbageReport.passed)
    }

    @Test func transcodesPhotoToHEICKeepingPixelsAndMetadata() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.jpg")
        let output = root.appendingPathComponent("copy.heic")
        try MediaFixture.makePhoto(at: source, width: 1200, height: 900, quality: 1.0)
        let sourceSize = MediaFixture.fileSize(source)
        #expect(sourceSize > 100_000)

        let asset = photoAsset(size: sourceSize)
        let original = ExportedOriginal(url: source, kind: .photo,
                                        uniformTypeIdentifier: "public.jpeg", byteSize: sourceSize)
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .balanced, overrides: .none, photoFormat: .heic, outputURL: output
        )

        let copySize = MediaFixture.fileSize(output)
        #expect(copySize > 0)
        #expect(copySize < sourceSize)

        let copyFacts = try MediaProbe.photoFacts(at: output)
        #expect(copyFacts.pixelWidth == 1200)
        #expect(copyFacts.pixelHeight == 900)
        let decoded = try MediaProbe.decodePhotoFully(at: output)
        #expect(decoded.width == 1200)
        #expect(decoded.height == 900)

        let sourceRef = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetType(sourceRef) as String? == "public.heic")
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyOrientation] as? Int == 1)
        let gps = try #require(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        let latitude = try #require(gps[kCGImagePropertyGPSLatitude] as? Double)
        #expect(abs(latitude - 46.2) < 0.000_001)
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifUserComment] as? String == "Shrinkers test photo")

        let verification = await MediaVerifier().verify(original: original, copyURL: output, kind: .photo)
        #expect(verification.passed, "\(verification.readableReason)")
        #expect(verification.copy?.pixelWidth == 1200)
        #expect(verification.copy?.pixelHeight == 900)
    }

    @Test func downscalesLargePhotosTo12MPOnlyForSmallestWithOptIn() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("48mp.jpg")
        try MediaFixture.makePhoto(at: source, width: 4800, height: 3600, quality: 1.0)
        let sourceSize = MediaFixture.fileSize(source)
        let asset = AssetSnapshot(
            localIdentifier: "48mp", pixelWidth: 4800, pixelHeight: 3600,
            byteSize: sourceSize, uniformTypeIdentifier: "public.jpeg"
        )
        let original = ExportedOriginal(
            url: source, kind: .photo,
            uniformTypeIdentifier: "public.jpeg", byteSize: sourceSize
        )
        let optIn = EncodingOverrides(downscalePhotosTo12MP: true)

        let downscaled = root.appendingPathComponent("copy.heic")
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .max, overrides: optIn,
            photoFormat: .heic, outputURL: downscaled
        )
        let facts = try MediaProbe.photoFacts(at: downscaled)
        #expect(facts.pixelWidth == 4000)
        #expect(facts.pixelHeight == 3000)
        #expect(facts.byteSize < sourceSize)
        let decoded = try MediaProbe.decodePhotoFully(at: downscaled)
        #expect(decoded.width == 4000)
        #expect(decoded.height == 3000)
        let passing = await MediaVerifier().verify(
            original: original, copyURL: downscaled, kind: .photo,
            downscales4KTo1080p: false, photoDownscalesTo12MP: true
        )
        #expect(passing.passed, "\(passing.readableReason)")
        let unexpected = await MediaVerifier().verify(
            original: original, copyURL: downscaled, kind: .photo
        )
        #expect(!unexpected.passed)

        // Metadata still rides along at the smaller size.
        let sourceRef = try #require(CGImageSourceCreateWithURL(downscaled as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyOrientation] as? Int == 1)
        let gps = try #require(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        let latitude = try #require(gps[kCGImagePropertyGPSLatitude] as? Double)
        #expect(abs(latitude - 46.2) < 0.000_001)

        // Without the opt-in, and in presets other than Smallest files, the
        // original pixel dimensions are kept.
        for (preset, overrides) in [(Preset.max, EncodingOverrides.none), (.balanced, optIn)] {
            let kept = root.appendingPathComponent("kept-\(preset.rawValue).heic")
            try await ShrinkersMediaConverter().compress(
                original: original, asset: asset, preset: preset, overrides: overrides,
                photoFormat: .heic, outputURL: kept
            )
            let keptFacts = try MediaProbe.photoFacts(at: kept)
            #expect(keptFacts.pixelWidth == 4800)
            #expect(keptFacts.pixelHeight == 3600)
        }
    }

    @Test func transcodesPhotoToJPEGAndMatchOriginal() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.jpg")
        try MediaFixture.makePhoto(at: source, width: 800, height: 600, quality: 1.0)
        let sourceSize = MediaFixture.fileSize(source)
        let asset = photoAsset(size: sourceSize)
        let original = ExportedOriginal(url: source, kind: .photo,
                                        uniformTypeIdentifier: "public.jpeg", byteSize: sourceSize)

        let jpegOutput = root.appendingPathComponent("copy.jpg")
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .max, overrides: .none, photoFormat: .jpeg, outputURL: jpegOutput
        )
        let jpegSize = MediaFixture.fileSize(jpegOutput)
        #expect(jpegSize > 0)
        #expect(jpegSize < sourceSize)
        let jpegSource = try #require(CGImageSourceCreateWithURL(jpegOutput as CFURL, nil))
        #expect(CGImageSourceGetType(jpegSource) as String? == "public.jpeg")
        let jpegFacts = try MediaProbe.photoFacts(at: jpegOutput)
        #expect(jpegFacts.pixelWidth == 800)
        #expect(jpegFacts.pixelHeight == 600)
        let jpegVerification = await MediaVerifier().verify(original: original, copyURL: jpegOutput, kind: .photo)
        #expect(jpegVerification.passed, "\(jpegVerification.readableReason)")

        let matchOutput = root.appendingPathComponent("match.jpg")
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .balanced, overrides: .none, photoFormat: .matchOriginal, outputURL: matchOutput
        )
        let matchSource = try #require(CGImageSourceCreateWithURL(matchOutput as CFURL, nil))
        #expect(CGImageSourceGetType(matchSource) as String? == "public.jpeg")
    }

    @Test func photoProbeAndVerifierRejectTruncatedFiles() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let full = root.appendingPathComponent("full.jpg")
        try MediaFixture.makePhoto(at: full, width: 800, height: 600, quality: 0.9)
        let fullData = try Data(contentsOf: full)
        let truncated = root.appendingPathComponent("truncated.jpg")
        try fullData.prefix(fullData.count / 2).write(to: truncated)

        #expect(throws: (any Error).self) {
            try MediaProbe.decodePhotoFully(at: truncated)
        }

        let original = ExportedOriginal(url: full, kind: .photo,
                                        uniformTypeIdentifier: "public.jpeg", byteSize: Int64(fullData.count))
        let report = await MediaVerifier().verify(original: original, copyURL: truncated, kind: .photo)
        #expect(!report.passed)

        let garbage = root.appendingPathComponent("garbage.jpg")
        try Data("not an image".utf8).write(to: garbage)
        let garbageReport = await MediaVerifier().verify(original: original, copyURL: garbage, kind: .photo)
        #expect(!garbageReport.passed)
    }

    @Test func jpegTrailersAreCompleteButTruncationIsNot() throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let full = root.appendingPathComponent("full.jpg")
        try MediaFixture.makePhoto(at: full, width: 800, height: 600, quality: 0.9)
        let fullData = try Data(contentsOf: full)
        #expect(MediaProbe.isStructurallyComplete(fullData, typeIdentifier: "public.jpeg"))

        var trailer = fullData
        trailer.append(Data(["M", "M", "*", "MCC_DataSEFT"].joined().utf8))
        #expect(MediaProbe.isStructurallyComplete(trailer, typeIdentifier: "public.jpeg"))

        var seftWithoutEOI = fullData.dropLast(2)
        seftWithoutEOI.append(Data("SEFT".utf8))
        #expect(MediaProbe.isStructurallyComplete(seftWithoutEOI, typeIdentifier: "public.jpeg"))

        #expect(!MediaProbe.isStructurallyComplete(fullData.prefix(fullData.count / 2), typeIdentifier: "public.jpeg"))
        #expect(!MediaProbe.isStructurallyComplete(Data("not an image".utf8), typeIdentifier: "public.jpeg"))
    }

    @Test func missingPhotoCopyReportsMissing() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.jpg")
        try MediaFixture.makePhoto(at: source, width: 200, height: 200)
        let original = ExportedOriginal(url: source, kind: .photo,
                                        uniformTypeIdentifier: "public.jpeg", byteSize: MediaFixture.fileSize(source))
        let report = await MediaVerifier().verify(
            original: original, copyURL: root.appendingPathComponent("missing.heic"), kind: .photo
        )
        #expect(report.failures == [.copyMissing])
    }

    @Test func livePhotosAreRefusedByTheConverter() async {
        let asset = AssetSnapshot(localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024,
                                  isLivePhoto: true, byteSize: 21_000_000)
        let original = ExportedOriginal(url: URL(fileURLWithPath: "/tmp/never.heic"), kind: .livePhoto,
                                        uniformTypeIdentifier: "public.heic", byteSize: 21_000_000)
        do {
            try await ShrinkersMediaConverter().compress(
                original: original, asset: asset, preset: .balanced, overrides: .none, photoFormat: .heic,
                outputURL: URL(fileURLWithPath: "/tmp/never-copy.heic")
            )
            Issue.record("Live Photo compression should throw")
        } catch {
            #expect(error.localizedDescription.contains("Live Photos are skipped"))
        }
    }
}
