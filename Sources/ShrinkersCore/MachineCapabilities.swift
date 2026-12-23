import Foundation

/// What this Mac can do. Shrinkers runs on older macOS than the features it
/// targets, and some Photos capabilities only exist on newer systems;
/// the UI warns before the user spends time on a flow that cannot finish.
public struct MachineCapabilities: Equatable, Sendable {
    /// Replacing a Photos original needs PhotoKit's synced-only iCloud
    /// lookup (macOS 27+). Folder sources have no such gate.
    public let photosReplacementAvailable: Bool
    /// Caption and keywords are native PhotoKit fields on macOS 27+;
    /// older systems fall back to Photos automation.
    public let nativePhotoMetadataAvailable: Bool

    public init(photosReplacementAvailable: Bool, nativePhotoMetadataAvailable: Bool) {
        self.photosReplacementAvailable = photosReplacementAvailable
        self.nativePhotoMetadataAvailable = nativePhotoMetadataAvailable
    }

    /// Deterministic default for the engine and tests; the app passes
    /// `.current` so the UI reflects the Mac it runs on.
    public static let unrestricted = MachineCapabilities(
        photosReplacementAvailable: true,
        nativePhotoMetadataAvailable: true
    )

    public static let photosReplacementMajorVersion = 27

    public static var current: MachineCapabilities {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return MachineCapabilities(
            photosReplacementAvailable: major >= photosReplacementMajorVersion,
            nativePhotoMetadataAvailable: major >= photosReplacementMajorVersion
        )
    }
}
