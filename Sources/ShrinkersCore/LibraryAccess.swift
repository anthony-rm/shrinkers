import Foundation

/// The one seam between the pure engine and the photo library.
///
/// `ShrinkersPhotoKit` provides the real implementation; tests and demo mode
/// provide fakes. Nothing in `ShrinkersCore` may import Photos (enforced by
/// scripts/verify_swift.sh), so every library read is a method here.
public protocol LibraryLoader: Sendable {
    /// Every asset in the library, unordered. Hidden assets are included:
    /// hiding is not deletion, and a hidden item still takes room.
    func loadAll() async throws -> [AssetSnapshot]
}

public enum LibraryAccessStatus: Sendable, Equatable {
    case notDetermined
    case granted
    case denied
}

/// Photo-library access as the flow needs it. The real implementation lives
/// in `ShrinkersPhotoKit`.
public protocol LibraryAccess: Sendable {
    /// Current answer, without prompting.
    func currentStatus() async -> LibraryAccessStatus
    /// The system prompt, once. Returns the answer.
    func requestAccess() async -> LibraryAccessStatus
}
