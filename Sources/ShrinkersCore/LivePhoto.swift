import Foundation

/// Explicit choice for a Live Photo. Live Photos are never converted or
/// recompressed implicitly.
public enum LivePhotoAction: String, Codable, Equatable, Sendable {
    /// Keep only the still image as a regular photo; the motion clip is dropped.
    case convertToStill
    /// Keep the item as a Live Photo and shrink both its still and motion clip.
    case compressLivePhoto

    public var outputKind: MediaKind {
        switch self {
        case .convertToStill: return .photo
        case .compressLivePhoto: return .livePhoto
        }
    }
}

/// Which still becomes the cover image. A motion frame is identified by its
/// offset in the paired video; `nil` keeps the original full-resolution still.
public struct LivePhotoPlan: Equatable, Sendable {
    public let action: LivePhotoAction
    public let stillFrameTime: TimeInterval?

    public init(action: LivePhotoAction, stillFrameTime: TimeInterval? = nil) {
        self.action = action
        self.stillFrameTime = stillFrameTime.map { max(0, $0) }
    }

    public var usesMotionFrame: Bool { stillFrameTime != nil }
}
