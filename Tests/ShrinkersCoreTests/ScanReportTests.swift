import Foundation
import Testing
@testable import ShrinkersCore

@Suite struct ScanReportTests {
    private func video(_ id: String, size: Int64?, minutesAgo: Double = 0) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id,
            creationDate: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60),
            pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 60, byteSize: size
        )
    }

    private func photo(_ id: String, size: Int64?, minutesAgo: Double = 0) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id,
            creationDate: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60),
            pixelWidth: 4032, pixelHeight: 3024,
            byteSize: size
        )
    }

    @Test func ranksLargestFirstAndUnknownLast() {
        let report = ScanReport(assets: [
            photo("small", size: 5_000_000),
            AssetSnapshot(localIdentifier: "unknown", pixelWidth: 4032, pixelHeight: 3024),
            video("big", size: 900_000_000),
        ])
        #expect(report.assets.map(\.localIdentifier) == ["big", "small", "unknown"])
    }

    @Test func tiesBreakByNewerDateThenIdentifier() {
        let report = ScanReport(assets: [
            AssetSnapshot(localIdentifier: "a", creationDate: Date(timeIntervalSince1970: 100), byteSize: 10),
            AssetSnapshot(localIdentifier: "b", creationDate: Date(timeIntervalSince1970: 200), byteSize: 10),
            AssetSnapshot(localIdentifier: "c", creationDate: Date(timeIntervalSince1970: 200), byteSize: 10),
        ])
        #expect(report.assets.map(\.localIdentifier) == ["b", "c", "a"])
    }

    @Test func totalsExcludeUnknownSizesAndSplitByKind() {
        let live = AssetSnapshot(
            localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024,
            isLivePhoto: true, byteSize: 21_000_000
        )
        let report = ScanReport(assets: [
            video("v1", size: 100_000_000),
            video("v2", size: 50_000_000),
            photo("p1", size: 10_000_000),
            photo("p-unknown", size: nil),
            live,
        ])
        #expect(report.assetCount == 5)
        #expect(report.sizedCount == 4)
        #expect(report.unknownSizeCount == 1)
        #expect(report.totalBytes == 181_000_000)
        #expect(report.totals(for: .video) == KindTotal(count: 2, bytes: 150_000_000))
        #expect(report.totals(for: .photo) == KindTotal(count: 2, bytes: 10_000_000))
        #expect(report.totals(for: .livePhoto) == KindTotal(count: 1, bytes: 21_000_000))
    }

    @Test func zeroSizeCountsAsUnknown() {
        let report = ScanReport(assets: [photo("p", size: 0)])
        #expect(report.sizedCount == 0)
        #expect(report.unknownSizeCount == 1)
        #expect(report.totalBytes == 0)
        #expect(report.totals(for: .photo) == KindTotal(count: 1, bytes: 0))
    }

    @Test func estimateCountsOnlyShrinkableSizedItems() {
        let report = ScanReport(assets: [
            video("v", size: 200_000_000),
            photo("p", size: nil),
            AssetSnapshot(localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024, isLivePhoto: true, byteSize: 21_000_000),
            photo("tiny", size: 1_000_000),
        ])
        let estimate = report.estimate(for: .balanced)
        #expect(estimate.shrinkableCount == 1)
        #expect(estimate.unknownSourceCount == 1)
        #expect(estimate.estimatedSavingsBytes == 146_305_280)
        #expect(estimate.savings(for: .video) == 146_305_280)
        #expect(estimate.savings(for: .livePhoto) == 0)
        #expect(estimate.savings(for: .photo) == 0)
    }

    @Test func emptyReportIsAllZero() {
        let report = ScanReport(assets: [])
        #expect(report.assetCount == 0)
        #expect(report.totalBytes == 0)
        #expect(report.totals(for: .video) == KindTotal())
        let estimate = report.estimate(for: .keep4K)
        #expect(estimate == PresetEstimate())
    }

    @Test func estimateAndTotalsCanLeaveRememberedItemsOut() {
        let report = ScanReport(assets: [
            video("keep", size: 200_000_000),
            video("open", size: 200_000_000),
            photo("p", size: 80_000_000),
            photo("p-unknown", size: nil),
        ])
        let all = report.estimate(for: .keep4K)
        #expect(all.shrinkableCount == 3)
        #expect(report.totals(for: .photo) == KindTotal(count: 2, bytes: 80_000_000))

        let excluded: Set<String> = ["keep", "p-unknown"]
        let remaining = report.estimate(for: .keep4K, excluding: excluded)
        #expect(remaining.shrinkableCount == 2)
        #expect(remaining.unknownSourceCount == 0)
        #expect(remaining.estimatedSavingsBytes == all.estimatedSavingsBytes - all.savings(for: .video) / 2)
        #expect(report.totals(for: .video, excluding: excluded) == KindTotal(count: 1, bytes: 200_000_000))
        #expect(report.totals(for: .photo, excluding: excluded) == KindTotal(count: 1, bytes: 80_000_000))
        #expect(report.totals(for: .video, excluding: ["open", "keep"]) == KindTotal())
    }
}
