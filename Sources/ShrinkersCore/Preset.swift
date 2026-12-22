import Foundation

/// Output quality tier. Raw cases are persisted in history/settings, so the
/// names stay stable. Every tier keeps the original pixel dimensions by
/// default; only the video bitrate target and photo encoder quality change.
/// Smallest files can explicitly opt into downscaling 4K video to 1080p.
public enum Preset: String, CaseIterable, Codable, Sendable {
    case keep4K
    case balanced
    case max
}
