import Foundation

public struct PixelDimensions: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// Explicit Smallest-files option: downscale 4K-and-larger video to 1080p.
/// Dimensions are orientation-aware: a landscape 4K clip becomes 1920×1080
/// and a portrait 4K clip becomes 1080×1920; odd aspect ratios fit inside
/// that box with even dimensions.
public enum VideoDownscale {
    public static let triggerLongEdge = 3840
    public static let landscapeTarget = PixelDimensions(width: 1920, height: 1080)
    public static let portraitTarget = PixelDimensions(width: 1080, height: 1920)

    public static func displayTarget(
        width: Int,
        height: Int,
        preset: Preset,
        overrides: EncodingOverrides
    ) -> PixelDimensions? {
        displayTarget(
            width: width, height: height,
            enabled: overrides.resolvedDownscale4KTo1080p(for: preset)
        )
    }

    public static func displayTarget(
        width: Int,
        height: Int,
        enabled: Bool
    ) -> PixelDimensions? {
        guard enabled, width > 0, height > 0, max(width, height) >= triggerLongEdge,
              let factor = scaleFactor(width: width, height: height) else { return nil }
        return PixelDimensions(
            width: evenDimensions(Double(width) * factor),
            height: evenDimensions(Double(height) * factor)
        )
    }

    /// Pixel dimensions written into the video track, preserving the track's
    /// natural orientation and preferred transform.
    public static func encodedDimensions(
        naturalWidth: Int,
        naturalHeight: Int,
        displayedWidth: Int,
        displayedHeight: Int,
        preset: Preset,
        overrides: EncodingOverrides
    ) -> PixelDimensions {
        let original = PixelDimensions(width: naturalWidth, height: naturalHeight)
        guard overrides.resolvedDownscale4KTo1080p(for: preset),
              let factor = scaleFactor(width: displayedWidth, height: displayedHeight) else {
            return original
        }
        return PixelDimensions(
            width: evenDimensions(Double(naturalWidth) * factor),
            height: evenDimensions(Double(naturalHeight) * factor)
        )
    }

    private static func scaleFactor(width: Int, height: Int) -> Double? {
        guard width > 0, height > 0, max(width, height) >= triggerLongEdge else { return nil }
        let box = width >= height
            ? (Double(landscapeTarget.width), Double(landscapeTarget.height))
            : (Double(portraitTarget.width), Double(portraitTarget.height))
        return min(box.0 / Double(width), box.1 / Double(height), 1)
    }

    private static func evenDimensions(_ value: Double) -> Int {
        let rounded = Int((value / 2).rounded()) * 2
        return max(2, rounded)
    }
}
