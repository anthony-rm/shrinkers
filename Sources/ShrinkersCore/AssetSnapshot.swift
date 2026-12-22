import Foundation

public enum MediaKind: String, CaseIterable, Codable, Sendable {
    case video
    case photo
    case livePhoto
}

/// One Photos item as the scan sees it.
///
/// `byteSize` is the original's reported size in bytes. PhotoKit does not
/// promise a size for every item (and nothing is downloaded to find one), so
/// nil means unknown — never zero, never an estimate.
public struct AssetSnapshot: Equatable, Identifiable, Codable, Sendable {
    public var localIdentifier: String
    public var creationDate: Date?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var isVideo: Bool
    public var duration: TimeInterval
    public var isLivePhoto: Bool
    public var isFavorite: Bool
    public var hasAdjustments: Bool
    public var isHidden: Bool
    public var byteSize: Int64?
    /// Photos' capture modification date; used for the live re-check before
    /// an original is removed.
    public var modificationDate: Date?
    /// Uniform type identifier of the original photo resource (for example
    /// `public.heic`); nil when Photos did not report one.
    public var uniformTypeIdentifier: String?

    public init(
        localIdentifier: String,
        creationDate: Date? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        isVideo: Bool = false,
        duration: TimeInterval = 0,
        isLivePhoto: Bool = false,
        isFavorite: Bool = false,
        hasAdjustments: Bool = false,
        isHidden: Bool = false,
        byteSize: Int64? = nil,
        modificationDate: Date? = nil,
        uniformTypeIdentifier: String? = nil
    ) {
        self.localIdentifier = localIdentifier
        self.creationDate = creationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isVideo = isVideo
        self.duration = duration
        self.isLivePhoto = isLivePhoto
        self.isFavorite = isFavorite
        self.hasAdjustments = hasAdjustments
        self.isHidden = isHidden
        self.byteSize = byteSize
        self.modificationDate = modificationDate
        self.uniformTypeIdentifier = uniformTypeIdentifier
    }

    public var id: String { localIdentifier }

    public var kind: MediaKind {
        if isLivePhoto { return .livePhoto }
        return isVideo ? .video : .photo
    }

    public var pixelCount: Int64 {
        Int64(max(0, pixelWidth)) * Int64(max(0, pixelHeight))
    }

    /// Positive bytes only; zero and negative values read as unknown.
    public var knownByteSize: Int64? {
        guard let byteSize, byteSize > 0 else { return nil }
        return byteSize
    }
}
