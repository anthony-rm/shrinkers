import Foundation

/// What the user decided about an item in the current review walk.
/// `.replace` is a pending mark consumed by the next commit; `.keep` is the
/// persistent keep memory (`keptIdentifiers`).
public enum ReviewDecision: String, Codable, Equatable, Sendable {
    case keep
    case replace
}

/// Identity of a scan result: changes when the asset set, sizes or
/// modification dates change.
public enum ReviewFingerprint {
    public static func make(for assets: [AssetSnapshot]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
        }
        mix("count:\(assets.count);")
        for asset in assets.sorted(by: { $0.localIdentifier < $1.localIdentifier }) {
            mix(asset.localIdentifier)
            mix("|")
            mix(String(asset.knownByteSize ?? -1))
            mix("|")
            mix(String(asset.modificationDate?.timeIntervalSince1970 ?? -1))
            mix("|")
            mix(String(asset.creationDate?.timeIntervalSince1970 ?? -1))
            mix(";")
        }
        return String(hash, radix: 16)
    }
}

/// Persistent review memory: the assets the user explicitly kept. Keeps are
/// preset-independent and survive scans, reviews and sessions, so a keep from
/// a previous walk still skips the item on the next one.
public struct ReviewSession: Codable, Equatable, Sendable {
    public var fingerprint: String
    public var keptIdentifiers: [String]
    public var savedAt: Date

    public init(
        fingerprint: String = "",
        keptIdentifiers: [String] = [],
        savedAt: Date = Date()
    ) {
        self.fingerprint = fingerprint
        self.keptIdentifiers = keptIdentifiers
        self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey {
        case fingerprint, keptIdentifiers, savedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fingerprint = try container.decodeIfPresent(String.self, forKey: .fingerprint) ?? ""
        keptIdentifiers = try container.decodeIfPresent([String].self, forKey: .keptIdentifiers) ?? []
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
    }
}

/// Small JSON store for the persistent keep memory. Best-effort: a missing or
/// unreadable file simply starts with no keeps.
public final class ReviewSessionStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = ReviewSessionStore.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Shrinkers", isDirectory: true)
            .appendingPathComponent("ReviewSession.json")
    }

    public func save(_ session: ReviewSession) {
        lock.lock()
        defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(session) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    public func load() -> ReviewSession? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(ReviewSession.self, from: data)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
