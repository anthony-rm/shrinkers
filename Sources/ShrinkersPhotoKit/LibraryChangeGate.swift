import Foundation
import Photos
import ShrinkersCore

/// Cross-session library change detection through PhotoKit's persistent
/// change token, mirroring Keepers. The contract is fail-closed: `nil` means
/// "PhotoKit could not produce a token" and is treated as stale.
public enum LibraryChangeGate {
    public static func captureToken() -> String? {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        guard let data = try? NSKeyedArchiver.archivedData(
            withRootObject: PHPhotoLibrary.shared().currentChangeToken,
            requiringSecureCoding: true
        ) else { return nil }
        return data.base64EncodedString()
    }

    /// True only when the stored token still describes the current library.
    public static func isUnchanged(since storedToken: String?) -> Bool {
        guard let stored = storedToken,
              let storedData = Data(base64Encoded: stored),
              let token = try? NSKeyedUnarchiver.unarchivedObject(
                ofClass: PHPersistentChangeToken.self, from: storedData
              )
        else { return false }

        guard let result = try? PHPhotoLibrary.shared().fetchPersistentChanges(since: token) else {
            return false
        }
        for _ in result { return false }
        return true
    }
}
