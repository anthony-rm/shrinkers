import Foundation

public enum HistoryOutcome: String, Codable, Sendable {
    case replaced
    case kept
    case undone
    case deleted
}

/// Everything needed to undo a Photos replacement: the backup of the
/// original file and the metadata it carried.
public struct HistoryUndo: Codable, Equatable, Sendable {
    public var backupPath: String
    public var metadata: ItemMetadata
    public var originalKind: String?
    /// Paired motion clip backup when the original was a Live Photo.
    public var backupMotionPath: String?

    public init(
        backupPath: String,
        metadata: ItemMetadata,
        originalKind: String? = nil,
        backupMotionPath: String? = nil
    ) {
        self.backupPath = backupPath
        self.metadata = metadata
        self.originalKind = originalKind
        self.backupMotionPath = backupMotionPath
    }
}

public struct HistoryEntry: Codable, Equatable, Sendable {
    public var recordID: String?
    public var completedAt: Date
    public var assetIdentifier: String
    public var kind: String
    public var preset: String
    public var sourceBytes: Int64
    public var resultBytes: Int64
    public var outcome: HistoryOutcome
    public var reason: String?
    public var copyIdentifier: String?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: TimeInterval
    public var creationDate: Date?
    public var undo: HistoryUndo?
    public var undoneRecordID: String?
    public var sourceWasFolder: Bool?

    public init(
        recordID: String? = nil,
        completedAt: Date = Date(),
        assetIdentifier: String,
        kind: String,
        preset: String,
        sourceBytes: Int64,
        resultBytes: Int64,
        outcome: HistoryOutcome,
        reason: String? = nil,
        copyIdentifier: String? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        duration: TimeInterval = 0,
        creationDate: Date? = nil,
        undo: HistoryUndo? = nil,
        undoneRecordID: String? = nil,
        sourceWasFolder: Bool? = nil
    ) {
        self.recordID = recordID
        self.completedAt = completedAt
        self.assetIdentifier = assetIdentifier
        self.kind = kind
        self.preset = preset
        self.sourceBytes = sourceBytes
        self.resultBytes = resultBytes
        self.outcome = outcome
        self.reason = reason
        self.copyIdentifier = copyIdentifier
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.creationDate = creationDate
        self.undo = undo
        self.undoneRecordID = undoneRecordID
        self.sourceWasFolder = sourceWasFolder
    }

    public var id: String {
        recordID ?? "\(completedAt.timeIntervalSince1970)-\(assetIdentifier)-\(copyIdentifier ?? "kept")"
    }

    public var savedBytes: Int64 {
        guard outcome == .replaced else { return 0 }
        return max(0, sourceBytes - resultBytes)
    }
}

public struct HistoryTotals: Equatable, Sendable {
    public let replacedCount: Int
    public let keptCount: Int
    public let undoneCount: Int
    public let deletedCount: Int
    public let savedBytes: Int64
    public let deletedBytes: Int64
    public let compressedSourceBytes: Int64
    public let compressedResultBytes: Int64

    public var spaceFreedBytes: Int64 { savedBytes + deletedBytes }

    public static func compute(_ entries: [HistoryEntry]) -> HistoryTotals {
        let undoneTargets = Set(entries.compactMap { entry -> String? in
            entry.outcome == .undone ? entry.undoneRecordID : nil
        })
        var replaced = 0
        var kept = 0
        var undone = 0
        var deleted = 0
        var saved: Int64 = 0
        var deletedBytes: Int64 = 0
        var source: Int64 = 0
        var result: Int64 = 0
        for entry in entries {
            switch entry.outcome {
            case .replaced:
                if undoneTargets.contains(entry.id) {
                    undone += 1
                    continue
                }
                replaced += 1
                saved += entry.savedBytes
                source += entry.sourceBytes
                result += entry.resultBytes
            case .kept:
                kept += 1
            case .undone:
                continue
            case .deleted:
                deleted += 1
                deletedBytes += max(0, entry.sourceBytes)
            }
        }
        return HistoryTotals(
            replacedCount: replaced,
            keptCount: kept,
            undoneCount: undone,
            deletedCount: deleted,
            savedBytes: saved,
            deletedBytes: deletedBytes,
            compressedSourceBytes: source,
            compressedResultBytes: result
        )
    }
}

/// Append-only JSON log of every library edit: replaced, kept (with reason),
/// undone and deleted entries. Entries are never rewritten or removed; an undo is a
/// new `.undone` record pointing at the replaced entry's `recordID`.
public final class HistoryLog: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var cachedEntries: [HistoryEntry]?
    private var cachedSize: UInt64?
    private var cachedModified: Date?

    public init(fileURL: URL = HistoryLog.defaultURL()) {
        self.fileURL = fileURL
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Shrinkers", isDirectory: true)
            .appendingPathComponent("History.json")
    }

    public func entries() throws -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return try readUnlocked()
    }

    public func append(_ entry: HistoryEntry) throws {
        lock.lock()
        defer { lock.unlock() }
        var list = try readUnlocked()
        var stored = entry
        if stored.recordID == nil {
            stored.recordID = UUID().uuidString
        }
        list.append(stored)
        try writeUnlocked(list)
    }

    private func readUnlocked() throws -> [HistoryEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cachedEntries = []
            cachedSize = nil
            cachedModified = nil
            return []
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes?[.size] as? NSNumber)?.uint64Value
        let modified = attributes?[.modificationDate] as? Date
        if let cachedEntries, cachedSize == size, cachedModified == modified {
            return cachedEntries
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else {
            cachedEntries = []
            cachedSize = size
            cachedModified = modified
            return []
        }
        let decoded = try decoder.decode([HistoryEntry].self, from: data)
        cachedEntries = decoded
        cachedSize = size
        cachedModified = modified
        return decoded
    }

    private func writeUnlocked(_ entries: [HistoryEntry]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try encoder.encode(entries)
        try data.write(to: fileURL, options: .atomic)
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        cachedEntries = entries
        cachedSize = (attributes?[.size] as? NSNumber)?.uint64Value
        cachedModified = attributes?[.modificationDate] as? Date
    }
}

extension HistoryEntry: Identifiable {}
