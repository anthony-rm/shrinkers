import Foundation

public enum ScanActivity: String, Equatable, Sendable {
    /// Fetching the asset list and comparing it with the cache.
    case opening
    /// Reading sizes/types from Photos resources on a cold scan.
    case measuring
    /// Reading sizes/types only for new or changed items.
    case updating
    /// Sorting the report and writing the cache.
    case finishing
}

public struct ScanProgress: Equatable, Sendable {
    public var activity: ScanActivity
    public var completed: Int
    public var total: Int
    public var reusedCount: Int
    public var estimatedRemaining: TimeInterval?

    public init(
        activity: ScanActivity,
        completed: Int = 0,
        total: Int = 0,
        reusedCount: Int = 0,
        estimatedRemaining: TimeInterval? = nil
    ) {
        self.activity = activity
        self.completed = completed
        self.total = total
        self.reusedCount = reusedCount
        self.estimatedRemaining = estimatedRemaining
    }

    public var fractionCompleted: Double? {
        guard total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

/// Small linear ETA helper: rate is completed work over wall time since
/// `start(at:)`. Deterministic for tests by injecting `now`.
public struct ScanETAEstimator: Sendable {
    private var startedAt: Date?

    public init(startedAt: Date? = nil) {
        self.startedAt = startedAt
    }

    public mutating func start(at now: Date = Date()) {
        startedAt = now
    }

    public mutating func update(completed: Int, total: Int, now: Date = Date()) -> TimeInterval? {
        guard total > 0, completed > 0 else { return nil }
        if completed >= total { return 0 }
        guard let startedAt else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed > 0 else { return nil }
        let rate = Double(completed) / elapsed
        guard rate > 0 else { return nil }
        return Double(total - completed) / rate
    }
}

/// A loader that reports scan progress while reading item facts, and can
/// reuse cached snapshots to skip unchanged items.
public protocol ProgressiveLibraryLoader: LibraryLoader {
    func loadAll(
        reusing cached: [AssetSnapshot],
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> [AssetSnapshot]
}
