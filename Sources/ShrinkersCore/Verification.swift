import Foundation

/// Measured facts about one media file, compared before and after encoding.
public struct MediaFacts: Codable, Equatable, Sendable {
    public let duration: TimeInterval
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let byteSize: Int64
    public let hasAudio: Bool

    public init(
        duration: TimeInterval = 0,
        pixelWidth: Int,
        pixelHeight: Int,
        byteSize: Int64,
        hasAudio: Bool = false
    ) {
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.byteSize = byteSize
        self.hasAudio = hasAudio
    }
}

public enum VerificationFailure: Equatable, Sendable {
    case copyMissing
    case emptyCopy
    case notSmaller(originalBytes: Int64, copyBytes: Int64)
    case durationMismatch(original: TimeInterval, copy: TimeInterval)
    case dimensionMismatch(originalWidth: Int, originalHeight: Int, copyWidth: Int, copyHeight: Int)
    case audioMissing
    case unreadable(String)

    /// The copy came out at or above the original's size: nothing to gain.
    public var isNotSmaller: Bool {
        if case .notSmaller = self { return true }
        return false
    }

    public var readableReason: String {
        switch self {
        case .copyMissing:
            return localized("The smaller copy wasn't written.")
        case .emptyCopy:
            return localized("The copy is empty.")
        case .notSmaller:
            return localized("The copy isn't smaller than the original.")
        case .durationMismatch:
            return localized("The copy's duration doesn't match the original.")
        case .dimensionMismatch:
            return localized("The copy's dimensions don't match the original.")
        case .audioMissing:
            return localized("The copy lost its audio track.")
        case .unreadable(let reason):
            return reason
        }
    }
}

/// Fail-closed acceptance rules: a copy is only accepted when every check
/// passes. Any failure keeps the original.
public enum VerificationRules {
    /// One quarter of a second: enough for container rounding, far below any
    /// edit that would change what the video is.
    public static let durationTolerance: TimeInterval = 0.25

    public static func failures(
        kind: MediaKind,
        original: MediaFacts,
        copy: MediaFacts,
        expectedDimensions: PixelDimensions? = nil,
        expectedDuration: TimeInterval? = nil
    ) -> [VerificationFailure] {
        var failures: [VerificationFailure] = []

        if copy.byteSize <= 0 {
            failures.append(.emptyCopy)
        } else if copy.byteSize >= original.byteSize {
            failures.append(.notSmaller(originalBytes: original.byteSize, copyBytes: copy.byteSize))
        }

        let expectedWidth = expectedDimensions?.width ?? original.pixelWidth
        let expectedHeight = expectedDimensions?.height ?? original.pixelHeight
        if copy.pixelWidth != expectedWidth || copy.pixelHeight != expectedHeight {
            failures.append(.dimensionMismatch(
                originalWidth: expectedWidth,
                originalHeight: expectedHeight,
                copyWidth: copy.pixelWidth,
                copyHeight: copy.pixelHeight
            ))
        }

        if kind == .video {
            // A trim removes time on purpose; everything else must keep the
            // original duration.
            let expected = expectedDuration ?? original.duration
            if abs(copy.duration - expected) > durationTolerance {
                failures.append(.durationMismatch(original: expected, copy: copy.duration))
            }
            if original.hasAudio && !copy.hasAudio {
                failures.append(.audioMissing)
            }
        }

        return failures
    }
}

public struct VerificationReport: Equatable, Sendable {
    public let failures: [VerificationFailure]
    public let original: MediaFacts?
    public let copy: MediaFacts?

    public init(failures: [VerificationFailure], original: MediaFacts?, copy: MediaFacts?) {
        self.failures = failures
        self.original = original
        self.copy = copy
    }

    public var passed: Bool { failures.isEmpty }

    public var readableReason: String {
        failures.map(\.readableReason).joined(separator: " ")
    }
}
