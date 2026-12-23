import CoreGraphics
import Foundation
import ImageIO
import ShrinkersCore

public enum PhotoTranscodeError: Error, LocalizedError, Equatable {
    case unreadable
    case incomplete
    case decodeFailed
    case unsupportedOutput(String)
    case encodeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadable: return localized("The photo couldn't be opened.")
        case .incomplete: return localized("The photo is incomplete or malformed.")
        case .decodeFailed: return localized("The photo couldn't be decoded.")
        case .unsupportedOutput(let type): return localized("Photos can't write %@.", type)
        case .encodeFailed: return localized("The photo couldn't be encoded.")
        }
    }
}

/// Re-encode one photo at its original pixel dimensions (or at about 12 MP
/// when the explicit downscale opt-in applies), preserving its metadata
/// (capture date, location, orientation, captions) and choosing the output
/// type from the user's format preference.
public struct PhotoTranscoder {
    public init() {}

    public func transcode(
        source: URL,
        sourceTypeIdentifier: String?,
        format: PhotoOutputFormat,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        downscalesTo12MP: Bool = false,
        outputURL: URL
    ) throws {
        guard let sourceRef = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            throw PhotoTranscodeError.unreadable
        }
        let status = CGImageSourceGetStatus(sourceRef)
        guard status == .statusComplete else {
            throw PhotoTranscodeError.incomplete
        }
        let frameStatus = CGImageSourceGetStatusAtIndex(sourceRef, 0)
        guard frameStatus == .statusComplete else {
            throw PhotoTranscodeError.incomplete
        }
        let sourceData = try Data(contentsOf: source, options: .mappedIfSafe)
        let actualSourceType = CGImageSourceGetType(sourceRef) as String?
        let resolvedSourceType = sourceTypeIdentifier ?? actualSourceType
        guard MediaProbe.isStructurallyComplete(sourceData, typeIdentifier: actualSourceType ?? resolvedSourceType) else {
            throw PhotoTranscodeError.incomplete
        }
        guard let image = CGImageSourceCreateImageAtIndex(sourceRef, 0, nil) else {
            throw PhotoTranscodeError.decodeFailed
        }
        let outputImage: CGImage
        if downscalesTo12MP,
           let target = PhotoDownscale.displayTarget(
               width: image.width, height: image.height, enabled: true
           ) {
            guard let scaled = Self.scaledImage(image, width: target.width, height: target.height) else {
                throw PhotoTranscodeError.encodeFailed
            }
            outputImage = scaled
        } else {
            outputImage = image
        }
        let outputType = format.outputTypeIdentifier(forOriginal: resolvedSourceType)
        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL, outputType as CFString, 1, nil
        ) else {
            throw PhotoTranscodeError.unsupportedOutput(outputType)
        }

        var properties = (CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) as? [CFString: Any]) ?? [:]
        properties[kCGImageDestinationLossyCompressionQuality] = EncodingTargets.photoQuality(preset: preset, overrides: overrides)
        if outputImage.width != image.width || outputImage.height != image.height {
            properties[kCGImagePropertyPixelWidth] = outputImage.width
            properties[kCGImagePropertyPixelHeight] = outputImage.height
        }
        CGImageDestinationAddImage(destination, outputImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw PhotoTranscodeError.encodeFailed
        }
    }

    private static func scaledImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let bitmapInfo = (hasAlpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: bitmapInfo
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// The single `MediaCompressing` implementation the app injects: video →
/// HEVC, photo → HEIC/JPEG. Live Photos are refused (skipped in v1).
public struct ShrinkersMediaConverter: MediaCompressing {
    public init() {}

    public func compress(
        original: ExportedOriginal,
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        trimRange: TrimRange?,
        outputURL: URL
    ) async throws {
        switch asset.kind {
        case .video:
            try await VideoTranscoder().transcode(
                source: original.url, preset: preset, overrides: overrides,
                to: outputURL, trimRange: trimRange
            )
        case .photo:
            guard trimRange == nil else {
                throw ReplacementError.compressFailed(localized("Only videos can be trimmed."))
            }
            let sourceType = original.uniformTypeIdentifier ?? asset.uniformTypeIdentifier
            try PhotoTranscoder().transcode(
                source: original.url,
                sourceTypeIdentifier: sourceType,
                format: photoFormat,
                preset: preset,
                overrides: overrides,
                downscalesTo12MP: overrides.resolvedDownscalePhotos(for: preset),
                outputURL: outputURL
            )
        case .livePhoto:
            throw ReplacementError.compressFailed(localized("Live Photos are skipped."))
        }
    }

    public func compressLivePhoto(
        original: ExportedOriginal,
        asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        plan: LivePhotoPlan,
        stillOutputURL: URL,
        motionOutputURL: URL?
    ) async throws {
        guard asset.kind == .livePhoto else {
            throw ReplacementError.compressFailed(localized("This item isn't a Live Photo."))
        }
        guard !asset.hasAdjustments else {
            throw ReplacementError.compressFailed(localized("Edited Live Photos are skipped."))
        }
        do {
            _ = try await LivePhotoEncoder().encode(
                original: original, plan: plan, format: photoFormat,
                preset: preset, overrides: overrides,
                stillOutputURL: stillOutputURL, motionOutputURL: motionOutputURL
            )
        } catch {
            if let frameError = error as? LivePhotoFrameError {
                throw ReplacementError.compressFailed(frameError.localizedDescription)
            }
            if let transcode = error as? VideoTranscodeError {
                throw ReplacementError.compressFailed(transcode.localizedDescription)
            }
            if let photo = error as? PhotoTranscodeError {
                throw ReplacementError.compressFailed(photo.localizedDescription)
            }
            throw ReplacementError.compressFailed(error.localizedDescription)
        }
    }
}
