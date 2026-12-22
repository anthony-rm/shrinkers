import Foundation

/// What the copy of a photo is encoded to. Videos always become HEVC; the
/// photo format is the user's choice (HEIC, JPEG, or whatever the original
/// used, mapped to HEIC/JPEG since those are the shrinkable targets).
public enum PhotoOutputFormat: String, CaseIterable, Codable, Sendable {
    case heic
    case jpeg
    case matchOriginal

    public func outputTypeIdentifier(forOriginal sourceUTI: String?) -> String {
        switch self {
        case .heic:
            return "public.heic"
        case .jpeg:
            return "public.jpeg"
        case .matchOriginal:
            let source = (sourceUTI ?? "").lowercased()
            if source == "public.heic" || source == "public.heif" { return "public.heic" }
            return "public.jpeg"
        }
    }

    public func fileExtension(forOriginal sourceUTI: String?) -> String {
        outputTypeIdentifier(forOriginal: sourceUTI) == "public.heic" ? "heic" : "jpg"
    }
}

/// The converter's targets, derived from the same bitrate family as
/// `SavingsEstimator` so the estimate and the actual encode agree in shape.
public enum EncodingTargets {
    public static let audioBitrate = SavingsEstimator.audioBitrate
    public static let minimumVideoBitrate = 250_000
    public static let maximumVideoBitrate = 60_000_000

    public static func videoBitrate(
        preset: Preset,
        pixelWidth: Int,
        pixelHeight: Int,
        framesPerSecond: Double,
        overrides: EncodingOverrides = .none
    ) -> Int {
        let pixels = Double(max(0, pixelWidth)) * Double(max(0, pixelHeight))
        let fps = framesPerSecond > 0 ? framesPerSecond : SavingsEstimator.assumedFramesPerSecond
        let bitsPerPixel = overrides.resolvedVideoBitsPerPixel(for: preset)
        let raw = pixels * fps * bitsPerPixel
        return Int(min(Double(maximumVideoBitrate), max(Double(minimumVideoBitrate), raw)))
    }

    public static func photoQuality(preset: Preset) -> Double {
        switch preset {
        case .keep4K: return 0.90
        case .balanced: return 0.80
        case .max: return 0.65
        }
    }

    public static func photoQuality(preset: Preset, overrides: EncodingOverrides) -> Double {
        overrides.resolvedPhotoQuality(for: preset)
    }
}
