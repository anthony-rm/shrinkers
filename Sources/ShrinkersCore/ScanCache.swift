import Foundation

/// Cross-session "the library changed" seam, mirroring Keepers. `nil` means
/// PhotoKit could not produce a token and must be treated as stale.
public protocol LibraryChangeTokens: Sendable {
    func captureToken() -> String?
    func isUnchanged(since token: String?) -> Bool
}

/// A loader that can refresh using previous snapshots, so expensive per-item
/// facts (Photos resources) are only re-read for new or modified items.
public protocol CachedLibraryLoader: LibraryLoader {
    func loadAll(reusing cached: [AssetSnapshot]) async throws -> [AssetSnapshot]
}

public struct ScanCacheEntry: Codable, Equatable, Sendable {
    public var version: Int
    public var libraryChangeToken: String
    public var assets: [AssetSnapshot]
    public var savedAt: Date

    public init(version: Int, libraryChangeToken: String, assets: [AssetSnapshot], savedAt: Date = Date()) {
        self.version = version
        self.libraryChangeToken = libraryChangeToken
        self.assets = assets
        self.savedAt = savedAt
    }
}

/// Persists the last scan under Application Support. An unchanged library
/// token restores the report without enumerating Photos at all; a changed
/// token still hands the cached assets to `CachedLibraryLoader` for an
/// incremental refresh.
public struct ScanCacheStore: Sendable {
    /// Bump when AssetSnapshot decoding or the scan's resource logic changes.
    public static let currentVersion = 1

    public var fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL) {
        self.fileURL = fileURL
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
    }

    public static func defaultStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScanCacheStore {
        let base: URL
        if let override = environment["SHRINKERS_DATA_DIR"], !override.isEmpty {
            base = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            base = support.appendingPathComponent("Shrinkers", isDirectory: true)
        }
        return ScanCacheStore(fileURL: base.appendingPathComponent("ScanCache.json"))
    }

    public func load() throws -> ScanCacheEntry {
        let data = try Data(contentsOf: fileURL)
        return try decoder.decode(ScanCacheEntry.self, from: data)
    }

    public func save(_ entry: ScanCacheEntry) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try encoder.encode(entry)
        try data.write(to: fileURL, options: .atomic)
    }

    public func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
