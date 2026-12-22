import Foundation

public struct PhotoLocation: Equatable, Sendable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct AlbumMembership: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Everything about a Photos item that must survive replacement. PhotoKit
/// carries date, location, favorite, hidden and albums; title, caption and
/// keywords come from Photos automation. A field that cannot be carried
/// blocks replacement.
public struct ItemMetadata: Codable, Equatable, Sendable {
    public var creationDate: Date?
    public var location: PhotoLocation?
    public var isFavorite: Bool
    public var isHidden: Bool
    public var hasAdjustments: Bool
    public var modificationDate: Date?
    public var albums: [AlbumMembership]
    public var title: String
    public var caption: String
    public var keywords: [String]

    public init(
        creationDate: Date? = nil,
        location: PhotoLocation? = nil,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        hasAdjustments: Bool = false,
        modificationDate: Date? = nil,
        albums: [AlbumMembership] = [],
        title: String = "",
        caption: String = "",
        keywords: [String] = []
    ) {
        self.creationDate = creationDate
        self.location = location
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasAdjustments = hasAdjustments
        self.modificationDate = modificationDate
        self.albums = albums
        self.title = title
        self.caption = caption
        self.keywords = keywords
    }
}

public enum MetadataIssue: Equatable, Sendable {
    case copyMissing
    case creationDateMismatch
    case locationMismatch
    case favoriteMismatch
    case hiddenMismatch
    case albumMissing(String)
    case titleMismatch
    case captionMismatch
    case keywordsMismatch

    public var readableReason: String {
        switch self {
        case .copyMissing:
            return localized("the copy isn't in the library")
        case .creationDateMismatch:
            return localized("its capture date changed")
        case .locationMismatch:
            return localized("its location changed")
        case .favoriteMismatch:
            return localized("its favorite state changed")
        case .hiddenMismatch:
            return localized("its hidden state changed")
        case .albumMissing(let title):
            return localized(
                "it isn't in the album %@",
                title.isEmpty ? localized("it came from") : "“\(title)”"
            )
        case .titleMismatch:
            return localized("its title changed")
        case .captionMismatch:
            return localized("its caption changed")
        case .keywordsMismatch:
            return localized("its keywords changed")
        }
    }
}

/// Pure metadata comparison so the rules are testable without Photos.
public enum MetadataVerification {
    public static let creationDateTolerance: TimeInterval = 1.0
    public static let locationTolerance: Double = 0.000_001

    public static func failures(expected: ItemMetadata, actual: ItemMetadata) -> [MetadataIssue] {
        var issues: [MetadataIssue] = []

        switch (expected.creationDate, actual.creationDate) {
        case (nil, nil):
            break
        case (let expectedDate?, let actualDate?):
            if abs(expectedDate.timeIntervalSince(actualDate)) > creationDateTolerance {
                issues.append(.creationDateMismatch)
            }
        default:
            issues.append(.creationDateMismatch)
        }

        switch (expected.location, actual.location) {
        case (nil, nil):
            break
        case (let expectedLocation?, let actualLocation?):
            if abs(expectedLocation.latitude - actualLocation.latitude) > locationTolerance
                || abs(expectedLocation.longitude - actualLocation.longitude) > locationTolerance {
                issues.append(.locationMismatch)
            }
        default:
            issues.append(.locationMismatch)
        }

        if expected.isFavorite != actual.isFavorite {
            issues.append(.favoriteMismatch)
        }
        if expected.isHidden != actual.isHidden {
            issues.append(.hiddenMismatch)
        }

        let actualAlbums = Set(actual.albums.map(\.id))
        for album in expected.albums where !actualAlbums.contains(album.id) {
            issues.append(.albumMissing(album.title))
        }

        if expected.title != actual.title {
            issues.append(.titleMismatch)
        }
        if expected.caption != actual.caption {
            issues.append(.captionMismatch)
        }
        if Set(expected.keywords) != Set(actual.keywords) {
            issues.append(.keywordsMismatch)
        }

        return issues
    }
}

/// The original's live state, re-read right before it is removed.
public struct LiveOriginalState: Equatable, Sendable {
    public var exists: Bool
    public var modificationDate: Date?
    public var isFavorite: Bool
    public var hasAdjustments: Bool
    public var isHidden: Bool

    public init(
        exists: Bool = false,
        modificationDate: Date? = nil,
        isFavorite: Bool = false,
        hasAdjustments: Bool = false,
        isHidden: Bool = false
    ) {
        self.exists = exists
        self.modificationDate = modificationDate
        self.isFavorite = isFavorite
        self.hasAdjustments = hasAdjustments
        self.isHidden = isHidden
    }

    public func matches(_ metadata: ItemMetadata) -> Bool {
        guard exists else { return false }
        if isFavorite != metadata.isFavorite { return false }
        if isHidden != metadata.isHidden { return false }
        if hasAdjustments != metadata.hasAdjustments { return false }
        if let expected = metadata.modificationDate, let actual = modificationDate {
            if abs(expected.timeIntervalSince(actual)) > 0.001 { return false }
        }
        return true
    }
}

public enum CloudConfirmation: Equatable, Sendable {
    /// The library is not synced to iCloud, so there is no upload to wait for.
    case notNeeded
    /// The copy is backed by a synced iCloud record.
    case confirmed
    /// The copy is not confirmed yet; the original must stay.
    case unconfirmed(String)
}

public struct ReplacementContext: Sendable {
    public let original: AssetSnapshot
    public let metadata: ItemMetadata
    public let copyURL: URL
    public let copyTypeIdentifier: String
    public let copyPairedVideoURL: URL?
    public let copyPairedVideoTypeIdentifier: String?
    public let kind: MediaKind

    public init(
        original: AssetSnapshot,
        metadata: ItemMetadata,
        copyURL: URL,
        copyTypeIdentifier: String,
        kind: MediaKind,
        copyPairedVideoURL: URL? = nil,
        copyPairedVideoTypeIdentifier: String? = nil
    ) {
        self.original = original
        self.metadata = metadata
        self.copyURL = copyURL
        self.copyTypeIdentifier = copyTypeIdentifier
        self.kind = kind
        self.copyPairedVideoURL = copyPairedVideoURL
        self.copyPairedVideoTypeIdentifier = copyPairedVideoTypeIdentifier
    }
}
