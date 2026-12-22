import Foundation

/// Keeps a copy of each replaced original so a replacement can be undone
/// later. Backups are pruned by age and total size; when a backup is gone the
/// history entry stays but is no longer undoable.
public final class UndoBackupStore: @unchecked Sendable {
    public let root: URL
    private let lock = NSLock()

    public init(root: URL = UndoBackupStore.defaultRoot()) {
        self.root = root
    }

    public static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Shrinkers", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
    }

    /// Copies `originalURL` into the backup store under `recordID` and returns
    /// the backup file URL.
    public func store(originalURL: URL, recordID: String, fileExtension: String = "") throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        let directory = root.appendingPathComponent(recordID, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = fileExtension.isEmpty
            ? (originalURL.pathExtension.isEmpty ? "bin" : originalURL.pathExtension)
            : fileExtension
        let destination = directory.appendingPathComponent("original.\(ext)")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: originalURL, to: destination)
        return destination
    }

    /// Stores both files of a Live Photo original in one undo backup folder.
    public func storePair(
        originalURL: URL,
        pairedVideoURL: URL,
        recordID: String,
        fileExtension: String = ""
    ) throws -> (originalURL: URL, pairedVideoURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        let directory = root.appendingPathComponent(recordID, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = fileExtension.isEmpty
            ? (originalURL.pathExtension.isEmpty ? "bin" : originalURL.pathExtension)
            : fileExtension
        let stillDestination = directory.appendingPathComponent("original.\(ext)")
        let motionDestination = directory.appendingPathComponent("original-motion.mov")
        do {
            try FileManager.default.copyItem(at: originalURL, to: stillDestination)
            try FileManager.default.copyItem(at: pairedVideoURL, to: motionDestination)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return (stillDestination, motionDestination)
    }

    public func remove(backupPath: String) {
        lock.lock()
        defer { lock.unlock() }
        let url = URL(fileURLWithPath: backupPath)
        let directory = url.deletingLastPathComponent()
        if directory.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") {
            try? FileManager.default.removeItem(at: directory)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Drops backups older than `maxAge`, then the oldest ones while the total
    /// exceeds `maxTotalBytes`. Returns the number of removed backup folders.
    @discardableResult
    public func prune(
        maxAge: TimeInterval = 30 * 86_400,
        maxTotalBytes: Int64 = 5_000_000_000,
        now: Date = Date()
    ) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: root.path) else { return 0 }

        struct Backup {
            let url: URL
            let modified: Date
            let bytes: Int64
        }
        var backups: [Backup] = []
        for name in names {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            var bytes: Int64 = 0
            if let enumerator = manager.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) {
                while let file = enumerator.nextObject() as? URL {
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    bytes += Int64(size)
                }
            }
            backups.append(Backup(url: directory, modified: modified, bytes: bytes))
        }

        backups.sort { $0.modified > $1.modified }
        var removed = 0
        var keptBytes: Int64 = 0
        for backup in backups {
            let tooOld = now.timeIntervalSince(backup.modified) > maxAge
            let overBudget = keptBytes + backup.bytes > maxTotalBytes
            if tooOld || overBudget {
                try? manager.removeItem(at: backup.url)
                removed += 1
            } else {
                keptBytes += backup.bytes
            }
        }
        return removed
    }

    public func totalBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        while let file = enumerator.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

public enum UndoOutcome: Equatable, Sendable {
    case restored(restoredIdentifier: String)
    case failed(String)

    public var restoredIdentifier: String? {
        if case .restored(let identifier) = self { return identifier }
        return nil
    }
}

/// Restores a replaced original from its backup and removes the compressed
/// copy. Implemented per source (Photos or folder).
public protocol LibraryUndoing: Sendable {
    func undo(_ entry: HistoryEntry) async -> UndoOutcome
}
