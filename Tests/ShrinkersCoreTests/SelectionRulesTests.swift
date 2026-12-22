import Foundation
import Testing
@testable import ShrinkersCore

@Suite struct SelectionRulesTests {
    private func video(_ id: String, size: Int64?) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 60, byteSize: size
        )
    }

    private func photo(_ id: String, size: Int64?, width: Int = 4032, height: Int = 3024) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, pixelWidth: width, pixelHeight: height, byteSize: size
        )
    }

    @Test func thresholdsCoverTheExpectedPresets() {
        #expect(SelectionRules.thresholds == [25_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000])
        #expect(SelectionRules.defaultThreshold == 50_000_000)
    }

    @Test func selectsItemsAtOrAboveThresholdInRankedOrder() {
        let report = ScanReport(assets: [
            video("exact", size: 60_000_000),
            video("under", size: 49_999_999),
            video("big", size: 400_000_000),
        ])
        let ids = SelectionRules.selectedIdentifiers(in: report, preset: .balanced, minimumBytes: 50_000_000)
        #expect(ids == ["big", "exact"])
    }

    @Test func skipsLivePhotosEvenWhenLarge() {
        let live = AssetSnapshot(
            localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024,
            isLivePhoto: true, byteSize: 300_000_000
        )
        let report = ScanReport(assets: [live, video("v", size: 200_000_000)])
        let ids = SelectionRules.selectedIdentifiers(in: report, preset: .balanced, minimumBytes: 50_000_000)
        #expect(ids == ["v"])
    }

    @Test func skipsItemsEstimatedNotToShrink() {
        // Source equals the balanced projection: no gain, so it is not picked
        // even though it clears the threshold.
        let report = ScanReport(assets: [
            photo("flat", size: 1_371_686),
            video("v", size: 200_000_000),
        ])
        let ids = SelectionRules.selectedIdentifiers(in: report, preset: .balanced, minimumBytes: 1_000_000)
        #expect(ids == ["v"])
    }

    @Test func skipsItemsWithoutKnownSize() {
        let report = ScanReport(assets: [photo("unknown", size: nil)])
        #expect(SelectionRules.selectedIdentifiers(in: report, preset: .balanced, minimumBytes: 0).isEmpty)
    }

    @Test func estimatedSavingsSumsOnlyRequestedIdentifiers() {
        let report = ScanReport(assets: [
            video("v", size: 200_000_000),
            video("other", size: 300_000_000),
        ])
        let savings = SelectionRules.estimatedSavings(in: report, identifiers: ["v"], preset: .balanced)
        #expect(savings == 146_305_280)
        #expect(SelectionRules.estimatedSavings(in: report, identifiers: [], preset: .balanced) == 0)
        #expect(SelectionRules.estimatedSavings(in: report, identifiers: ["missing"], preset: .balanced) == 0)
    }

    @Test func higherPresetSavesAtLeastAsMuch() {
        let report = ScanReport(assets: [
            video("v", size: 200_000_000),
            photo("p", size: 12_000_000),
        ])
        let ids = SelectionRules.selectedIdentifiers(in: report, preset: .keep4K, minimumBytes: 0)
        let keep = SelectionRules.estimatedSavings(in: report, identifiers: ids, preset: .keep4K)
        let balanced = SelectionRules.estimatedSavings(in: report, identifiers: ids, preset: .balanced)
        let max = SelectionRules.estimatedSavings(in: report, identifiers: ids, preset: .max)
        #expect(keep < balanced)
        #expect(balanced < max)
    }
}
