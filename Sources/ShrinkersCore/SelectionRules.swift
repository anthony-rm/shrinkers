import Foundation

/// Which items the "select over" threshold picks from a scan report.
///
/// Selection is a pure function of the report and the preset, so the list
/// and the totals can never disagree. Live Photos are skipped (not shrunk in
/// v1); items already at or below their projected size are skipped too.
public enum SelectionRules {
    public static let megabyte: Int64 = 1_000_000
    public static let thresholds: [Int64] = [25, 50, 100, 250, 500].map { $0 * megabyte }
    public static let defaultThreshold: Int64 = 50 * megabyte

    public static func selectedIdentifiers(
        in report: ScanReport,
        preset: Preset,
        minimumBytes: Int64,
        overrides: EncodingOverrides = .none
    ) -> [String] {
        report.assets.compactMap { asset in
            guard let size = asset.knownByteSize, size >= minimumBytes,
                  SavingsEstimator.isEstimatedToShrink(asset, preset: preset, overrides: overrides) else { return nil }
            return asset.localIdentifier
        }
    }

    public static func estimatedSavings(
        in report: ScanReport,
        identifiers: [String],
        preset: Preset,
        overrides: EncodingOverrides = .none
    ) -> Int64 {
        let wanted = Set(identifiers)
        guard !wanted.isEmpty else { return 0 }
        return report.assets.reduce(Int64(0)) { sum, asset in
            guard wanted.contains(asset.localIdentifier),
                  let saving = SavingsEstimator.estimatedSavings(
                    for: asset, preset: preset, overrides: overrides
                  ) else {
                return sum
            }
            return sum + saving
        }
    }
}
