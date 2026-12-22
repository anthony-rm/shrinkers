import Foundation

/// A compression run that has produced verified copies in staging. Persisted
/// after every prepared item and after every preview decision so quitting the
/// app does not throw away completed encodes; the next launch can reopen the
/// preview queue instead of compressing again.
public struct PreparedRun: Codable, Equatable, Sendable {
    public var runDirectoryPath: String
    public var plannedCount: Int
    public var remaining: [PreparedItem]
    public var results: [ItemRunResult]
    public var sourceIsFolder: Bool?
    public var savedAt: Date

    public init(
        runDirectoryPath: String,
        plannedCount: Int,
        remaining: [PreparedItem],
        results: [ItemRunResult],
        sourceIsFolder: Bool? = nil,
        savedAt: Date = Date()
    ) {
        self.runDirectoryPath = runDirectoryPath
        self.plannedCount = plannedCount
        self.remaining = remaining
        self.results = results
        self.sourceIsFolder = sourceIsFolder
        self.savedAt = savedAt
    }
}

public final class PreparedRunStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = PreparedRunStore.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Shrinkers", isDirectory: true)
            .appendingPathComponent("PreparedRun.json")
    }

    public func load() -> PreparedRun? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(PreparedRun.self, from: data)
    }

    public func save(_ run: PreparedRun) {
        lock.lock()
        defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(run) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    public func delete() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
