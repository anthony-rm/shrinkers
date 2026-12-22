import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import ShrinkersCore

public enum LivePhotoFrameError: Error, LocalizedError, Equatable {
    case unavailable
    case extractFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return localized("This Live Photo's motion clip isn't available.")
        case .extractFailed(let reason):
            return localized("The frame couldn't be read from the motion clip. %@", reason)
        }
    }
}

/// Pulls a still frame out of the paired motion clip. Frames are oriented the
/// same way the video plays (`appliesPreferredTrackTransform`).
public enum LivePhotoFrameExtractor {
    public static func frame(
        at time: TimeInterval,
        from videoURL: URL
    ) async throws -> (image: CGImage, actualTime: TimeInterval) {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let upper = max(0, duration.seconds - 0.001)
        let clamped = min(max(0, time), upper)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let requested = CMTime(seconds: clamped, preferredTimescale: 600)
        var actual = CMTime.zero
        do {
            let image = try generator.copyCGImage(at: requested, actualTime: &actual)
            return (image, actual.seconds)
        } catch {
            // Some clips have no frame exactly on a 600-timescale boundary.
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
            do {
                let image = try generator.copyCGImage(at: requested, actualTime: &actual)
                return (image, actual.seconds)
            } catch {
                throw LivePhotoFrameError.extractFailed(error.localizedDescription)
            }
        }
    }
}

public struct LivePhotoEncodedStill: Sendable {
    public let width: Int
    public let height: Int
    public let actualFrameTime: TimeInterval?
}

/// Encodes the still and, when keeping the Live Photo, the paired motion clip.
/// The motion clip keeps its QuickTime metadata tracks (content identifier and
/// still-image time) so Photos can pair the result.
public struct LivePhotoEncoder {
    public init() {}

    public func encode(
        original: ExportedOriginal,
        plan: LivePhotoPlan,
        format: PhotoOutputFormat,
        preset: Preset,
        overrides: EncodingOverrides,
        stillOutputURL: URL,
        motionOutputURL: URL?
    ) async throws -> LivePhotoEncodedStill {
        let still = try await encodeStill(
            original: original,
            plan: plan,
            format: format,
            preset: preset,
            overrides: overrides,
            outputURL: stillOutputURL
        )
        if plan.action == .compressLivePhoto {
            guard let paired = original.pairedVideoURL, let motionOutputURL else {
                throw LivePhotoFrameError.unavailable
            }
            var motionOverrides = overrides
            motionOverrides.downscale4KTo1080p = false
            try await VideoTranscoder().transcode(
                source: paired, preset: preset, overrides: motionOverrides, to: motionOutputURL,
                preserveTimedMetadata: true, stillImageTime: plan.stillFrameTime,
                dropsStillImageTransform: plan.stillFrameTime != nil
            )
        }
        return still
    }

    private func encodeStill(
        original: ExportedOriginal,
        plan: LivePhotoPlan,
        format: PhotoOutputFormat,
        preset: Preset,
        overrides: EncodingOverrides,
        outputURL: URL
    ) async throws -> LivePhotoEncodedStill {
        if let frameTime = plan.stillFrameTime {
            guard let paired = original.pairedVideoURL else {
                throw LivePhotoFrameError.unavailable
            }
            let frame = try await LivePhotoFrameExtractor.frame(at: frameTime, from: paired)
            try writeFrame(
                frame.image,
                originalStill: original,
                format: format,
                preset: preset,
                overrides: overrides,
                outputURL: outputURL
            )
            return LivePhotoEncodedStill(
                width: frame.image.width, height: frame.image.height,
                actualFrameTime: frame.actualTime
            )
        }

        try PhotoTranscoder().transcode(
            source: original.url,
            sourceTypeIdentifier: original.uniformTypeIdentifier,
            format: format,
            preset: preset,
            overrides: overrides,
            outputURL: outputURL
        )
        let facts = try MediaProbe.photoFacts(at: outputURL)
        return LivePhotoEncodedStill(
            width: facts.pixelWidth, height: facts.pixelHeight, actualFrameTime: nil
        )
    }

    private func writeFrame(
        _ image: CGImage,
        originalStill: ExportedOriginal,
        format: PhotoOutputFormat,
        preset: Preset,
        overrides: EncodingOverrides,
        outputURL: URL
    ) throws {
        let outputType = format.outputTypeIdentifier(forOriginal: originalStill.uniformTypeIdentifier)
        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL, outputType as CFString, 1, nil
        ) else {
            throw PhotoTranscodeError.unsupportedOutput(outputType)
        }
        let width = image.width
        let height = image.height
        var properties = Self.frameProperties(
            from: originalStill.url, width: width, height: height
        )
        properties[kCGImageDestinationLossyCompressionQuality] = EncodingTargets.photoQuality(
            preset: preset, overrides: overrides
        )
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw PhotoTranscodeError.encodeFailed
        }
    }

    private static func frameProperties(
        from originalURL: URL,
        width: Int,
        height: Int
    ) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        guard let source = CGImageSourceCreateWithURL(originalURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return result }
        result[kCGImagePropertyOrientation] = 1
        if let maker = props[kCGImagePropertyMakerAppleDictionary] {
            result[kCGImagePropertyMakerAppleDictionary] = maker
        }
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = width
            exif[kCGImagePropertyExifPixelYDimension] = height
            result[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        if let gps = props[kCGImagePropertyGPSDictionary] {
            result[kCGImagePropertyGPSDictionary] = gps
        }
        return result
    }
}
