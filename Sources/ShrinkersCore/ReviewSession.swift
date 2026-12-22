import Foundation

public enum ReviewDecision: String, Codable, Equatable, Sendable {
    case keep
    case compress
}

/// Identity of a scan result: changes when the asset set, sizes or
/// modification dates change. Saved review decisions only restore when the
/// library still matches.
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

public struct ReviewSession: Codable, Equatable, Sendable {
    public var fingerprint: String
    public var decisions: [String: ReviewDecision]
    public var savedAt: Date

    public init(fingerprint: String, decisions: [String: ReviewDecision], savedAt: Date = Date()) {
        self.fingerprint = fingerprint
        self.decisions = decisions
        self.savedAt = savedAt
    }
}

/// Small JSON store for "keep or compress" decisions, so a review pass can
/// resume after quitting. Best-effort: a missing or unreadable file simply
/// starts a fresh review.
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
