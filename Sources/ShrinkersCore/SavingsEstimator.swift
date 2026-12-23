import Foundation

/// First-pass estimate of what a preset would produce.
///
/// These are bitrate heuristics, not encoder output: scanning must stay
/// read-only and must never download an iCloud-only original just to answer
/// "how much would this save?". Every caller labels the result an estimate
/// until a real encode replaces it.
public enum SavingsEstimator {
    /// PhotoKit does not expose frame rate; 30 fps is the yardstick for every
    /// video, so a 60 fps original reads as conservative (bigger saving).
    public static let assumedFramesPerSecond: Double = 30
    public static let audioBitrate: Double = 192_000

    public static let videoBitsPerPixelPerFrame: [Preset: Double] = [
        .keep4K: 0.050,
        .balanced: 0.028,
        .max: 0.014,
    ]

    public static let photoBitsPerPixel: [Preset: Double] = [
        .keep4K: 1.4,
        .balanced: 0.9,
        .max: 0.55,
    ]

    /// Estimated size of the compressed copy, or nil when the scan lacks the
    /// facts to estimate it (Live Photo, unknown duration, no pixel size).
    /// A trim range scales the projection by the kept share of the timeline.
    public static func projectedByteSize(
        for asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        trimRange: TrimRange? = nil
    ) -> Int64? {
        let fullProjection: Int64?
        switch asset.kind {
        case .livePhoto:
            return nil
        case .video:
            guard asset.duration > 0, asset.pixelCount > 0 else { return nil }
            let output = VideoDownscale.displayTarget(
                width: asset.pixelWidth, height: asset.pixelHeight,
                preset: preset, overrides: overrides
            )
            let pixels = Double((output?.width ?? asset.pixelWidth) * (output?.height ?? asset.pixelHeight))
            let bitsPerPixel = overrides.resolvedVideoBitsPerPixel(for: preset)
            let videoBitsPerSecond = pixels * assumedFramesPerSecond * bitsPerPixel
            let totalBits = (videoBitsPerSecond + Double(overrides.resolvedAudioBitrate())) * asset.duration
            fullProjection = Int64((totalBits / 8).rounded())
        case .photo:
            guard asset.pixelCount > 0 else { return nil }
            let output = PhotoDownscale.displayTarget(
                width: asset.pixelWidth, height: asset.pixelHeight,
                preset: preset, overrides: overrides
            )
            let pixels = output.map { Double($0.width) * Double($0.height) } ?? Double(asset.pixelCount)
            let bitsPerPixel = overrides.resolvedPhotoBitsPerPixel(for: preset)
            fullProjection = Int64((pixels * bitsPerPixel / 8).rounded())
        }
        guard let full = fullProjection else { return nil }
        guard let trimRange, let range = trimRange.resolved(forTotalDuration: asset.duration) else {
            return full
        }
        return Int64((Double(full) * (range.duration / asset.duration)).rounded())
    }

    /// Estimated bytes saved, 0 when the original is already at or below the
    /// projected size, nil when source size or projection is unknown. With a
    /// trim range the source side is the full original, so trimming always
    /// saves the removed timeline too.
    public static func estimatedSavings(
        for asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        trimRange: TrimRange? = nil
    ) -> Int64? {
        guard let source = asset.knownByteSize,
              let projected = projectedByteSize(
                  for: asset, preset: preset, overrides: overrides, trimRange: trimRange
              ) else {
            return nil
        }
        return max(0, source - projected)
    }

    public static func isEstimatedToShrink(
        _ asset: AssetSnapshot,
        preset: Preset,
        overrides: EncodingOverrides = .none
    ) -> Bool {
        (estimatedSavings(for: asset, preset: preset, overrides: overrides) ?? 0) > 0
    }
}
