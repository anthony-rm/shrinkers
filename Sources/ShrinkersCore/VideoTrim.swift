import Foundation

/// A chosen slice of a regular video, measured in seconds from the start.
/// Trimming re-encodes only this range; the title/caption/keywords, capture
/// date, location, albums and favorite/hidden state still carry over, and
/// the original is kept until the verified copy replaces it.
public struct TrimRange: Codable, Equatable, Sendable {
    public static let minimumDuration: TimeInterval = 0.5

    public let start: TimeInterval
    public let duration: TimeInterval

    public init(start: TimeInterval, duration: TimeInterval) {
        self.start = start
        self.duration = duration
    }

    public var end: TimeInterval { start + duration }

    /// The range actually encoded: clamped to the source, rounded to the
    /// millisecond, at least `minimumDuration` long, and strictly shorter
    /// than the source (a trim that keeps everything is a plain compress).
    /// Nil when the request cannot be satisfied.
    public func resolved(forTotalDuration total: TimeInterval) -> TrimRange? {
        guard total.isFinite, start.isFinite, duration.isFinite,
              total >= Self.minimumDuration * 2 else { return nil }
        let clampedStart = min(max(0, start), total)
        let clampedEnd = min(max(clampedStart, start + duration), total)
        let trimmed = ((clampedEnd - clampedStart) * 1000).rounded() / 1000
        guard trimmed >= Self.minimumDuration, trimmed < total else { return nil }
        let roundedStart = (clampedStart * 1000).rounded() / 1000
        return TrimRange(start: min(roundedStart, total - trimmed), duration: trimmed)
    }

    public static func isTrimmable(duration: TimeInterval) -> Bool {
        duration.isFinite && duration >= minimumDuration * 2
    }
}
