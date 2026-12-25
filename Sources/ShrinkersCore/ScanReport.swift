import Foundation

public struct KindTotal: Equatable, Sendable {
    public let count: Int
    public let bytes: Int64

    public init(count: Int = 0, bytes: Int64 = 0) {
        self.count = count
        self.bytes = bytes
    }
}

public struct PresetEstimate: Equatable, Sendable {
    public let estimatedSavingsBytes: Int64
    public let shrinkableCount: Int
    public let unknownSourceCount: Int
    public let savingsByKind: [MediaKind: Int64]

    public init(
        estimatedSavingsBytes: Int64 = 0,
        shrinkableCount: Int = 0,
        unknownSourceCount: Int = 0,
        savingsByKind: [MediaKind: Int64] = [:]
    ) {
        self.estimatedSavingsBytes = estimatedSavingsBytes
        self.shrinkableCount = shrinkableCount
        self.unknownSourceCount = unknownSourceCount
        self.savingsByKind = savingsByKind
    }

    public func savings(for kind: MediaKind) -> Int64 {
        savingsByKind[kind] ?? 0
    }
}

/// A read-only snapshot of the library: what the scan measured and what each
/// preset is estimated to save. Nothing here changes the library.
public struct ScanReport: Equatable, Sendable {
    /// Largest first; unknown sizes last; deterministic tie-breaks.
    public let assets: [AssetSnapshot]
    public let totalBytes: Int64
    public let sizedCount: Int
    public let unknownSizeCount: Int
    public let totalsByKind: [MediaKind: KindTotal]

    public init(assets: [AssetSnapshot]) {
        let ranked = Self.ranked(assets)
        self.assets = ranked

        var totalBytes: Int64 = 0
        var sizedCount = 0
        var unknownSizeCount = 0
        var totals: [MediaKind: KindTotal] = [:]

        for asset in ranked {
            let existing = totals[asset.kind] ?? KindTotal()
            if let size = asset.knownByteSize {
                totalBytes += size
                sizedCount += 1
                totals[asset.kind] = KindTotal(count: existing.count + 1, bytes: existing.bytes + size)
            } else {
                unknownSizeCount += 1
                totals[asset.kind] = KindTotal(count: existing.count + 1, bytes: existing.bytes)
            }
        }

        self.totalBytes = totalBytes
        self.sizedCount = sizedCount
        self.unknownSizeCount = unknownSizeCount
        self.totalsByKind = totals
    }

    public var assetCount: Int { assets.count }

    public func totals(for kind: MediaKind) -> KindTotal {
        totalsByKind[kind] ?? KindTotal()
    }

    /// Kind totals with remembered items left out of the suggestion counts.
    public func totals(for kind: MediaKind, excluding excluded: Set<String>) -> KindTotal {
        guard !excluded.isEmpty else { return totals(for: kind) }
        var count = 0
        var bytes: Int64 = 0
        for asset in assets where asset.kind == kind && !excluded.contains(asset.localIdentifier) {
            count += 1
            if let size = asset.knownByteSize { bytes += size }
        }
        return KindTotal(count: count, bytes: bytes)
    }

    public func estimate(
        for preset: Preset,
        overrides: EncodingOverrides = .none,
        excluding excluded: Set<String> = []
    ) -> PresetEstimate {
        var savings: Int64 = 0
        var shrinkableCount = 0
        var unknownSourceCount = 0
        var byKind: [MediaKind: Int64] = [:]

        for asset in assets {
            if excluded.contains(asset.localIdentifier) { continue }
            guard asset.knownByteSize != nil else {
                unknownSourceCount += 1
                continue
            }
            guard let saving = SavingsEstimator.estimatedSavings(
                for: asset, preset: preset, overrides: overrides
            ), saving > 0 else {
                continue
            }
            savings += saving
            shrinkableCount += 1
            byKind[asset.kind, default: 0] += saving
        }

        return PresetEstimate(
            estimatedSavingsBytes: savings,
            shrinkableCount: shrinkableCount,
            unknownSourceCount: unknownSourceCount,
            savingsByKind: byKind
        )
    }

    private static func ranked(_ assets: [AssetSnapshot]) -> [AssetSnapshot] {
        assets.sorted { lhs, rhs in
            let leftSize = lhs.knownByteSize ?? -1
            let rightSize = rhs.knownByteSize ?? -1
            if leftSize != rightSize { return leftSize > rightSize }

            let leftDate = lhs.creationDate ?? .distantPast
            let rightDate = rhs.creationDate ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return lhs.localIdentifier < rhs.localIdentifier
        }
    }
}
