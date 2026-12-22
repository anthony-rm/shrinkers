import Foundation

public struct PhotosScriptMetadata: Equatable, Sendable {
    public var title: String
    public var caption: String
    public var keywords: [String]

    public init(title: String = "", caption: String = "", keywords: [String] = []) {
        self.title = title
        self.caption = caption
        self.keywords = keywords
    }

    public var isEmpty: Bool {
        title.isEmpty && caption.isEmpty && keywords.isEmpty
    }
}

/// Photos automation seam for the three fields PhotoKit cannot read or write:
/// title, caption (description) and keywords. Reads happen for every item so
/// "there was nothing to carry" is known rather than assumed.
public protocol PhotosScripting: Sendable {
    func readMetadata(identifier: String) async throws -> PhotosScriptMetadata
    func applyMetadata(_ metadata: PhotosScriptMetadata, to identifier: String) async throws
}
