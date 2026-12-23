import Foundation

/// Explicit Smallest-files option: photos above 12 MP are encoded at about
/// 12 MP with the same aspect ratio and orientation. Uniform scaling keeps
/// the stored pixel buffer and its EXIF orientation tag consistent, and the
/// option applies to regular photos only (Live Photos keep full resolution).
public enum PhotoDownscale {
    public static let maximumPixelCount: Int64 = 12_000_000
    /// The classic 12 MP photo (4032×3024) already sits at the target and is
    /// left alone; only photos larger than that are downscaled.
    public static let triggerPixelCount: Int64 = 4032 * 3024

    public static func displayTarget(
        width: Int,
        height: Int,
        preset: Preset,
        overrides: EncodingOverrides
    ) -> PixelDimensions? {
        displayTarget(
            width: width,
            height: height,
            enabled: overrides.resolvedDownscalePhotos(for: preset)
        )
    }

    public static func displayTarget(
        width: Int,
        height: Int,
        enabled: Bool
    ) -> PixelDimensions? {
        guard enabled, width > 0, height > 0 else { return nil }
        let pixels = Int64(width) * Int64(height)
        guard pixels > triggerPixelCount else { return nil }
        let factor = (Double(maximumPixelCount) / Double(pixels)).squareRoot()
        return PixelDimensions(
            width: max(1, Int((Double(width) * factor).rounded())),
            height: max(1, Int((Double(height) * factor).rounded()))
        )
    }
}
