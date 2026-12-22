import Foundation
import Testing
@testable import ShrinkersCore

// Swift Testing, not XCTest: the Command Line Tools bundle ships
// `Testing.framework` but no `XCTest`, so `import XCTest` fails to resolve here.

@Suite struct SavingsEstimatorTests {
    @Test func videoProjectionFollowsBitrateHeuristic() {
        let asset = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 10, byteSize: 200_000_000
        )
        #expect(SavingsEstimator.projectedByteSize(for: asset, preset: .keep4K) == 15_792_000)
        #expect(SavingsEstimator.projectedByteSize(for: asset, preset: .balanced) == 8_949_120)
        #expect(SavingsEstimator.projectedByteSize(for: asset, preset: .max) == 4_594_560)
        #expect(SavingsEstimator.estimatedSavings(for: asset, preset: .balanced) == 191_050_880)
    }

    @Test func lowerPresetsProjectSmallerCopies() {
        let video = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 1920, pixelHeight: 1080,
            isVideo: true, duration: 42, byteSize: 150_000_000
        )
        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 12_000_000
        )
        for asset in [video, photo] {
            let keep = SavingsEstimator.projectedByteSize(for: asset, preset: .keep4K)!
            let balanced = SavingsEstimator.projectedByteSize(for: asset, preset: .balanced)!
            let max = SavingsEstimator.projectedByteSize(for: asset, preset: .max)!
            #expect(keep > balanced)
            #expect(balanced > max)
        }
    }

    @Test func photoProjectionUsesPixelCount() {
        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 12_000_000
        )
        #expect(SavingsEstimator.projectedByteSize(for: photo, preset: .balanced) == 1_371_686)
    }

    @Test func livePhotosAreNeverEstimated() {
        let live = AssetSnapshot(
            localIdentifier: "l", pixelWidth: 4032, pixelHeight: 3024,
            isLivePhoto: true, byteSize: 21_000_000
        )
        for preset in Preset.allCases {
            #expect(SavingsEstimator.projectedByteSize(for: live, preset: preset) == nil)
            #expect(SavingsEstimator.estimatedSavings(for: live, preset: preset) == nil)
            #expect(!SavingsEstimator.isEstimatedToShrink(live, preset: preset))
        }
    }

    @Test func missingSourceSizeMeansNoSavings() {
        let asset = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 30, byteSize: nil
        )
        #expect(SavingsEstimator.projectedByteSize(for: asset, preset: .balanced) != nil)
        #expect(SavingsEstimator.estimatedSavings(for: asset, preset: .balanced) == nil)
        #expect(!SavingsEstimator.isEstimatedToShrink(asset, preset: .balanced))
    }

    @Test func missingDimensionsOrDurationMeansNoProjection() {
        let noDuration = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 3840, pixelHeight: 2160,
            isVideo: true, duration: 0, byteSize: 500_000_000
        )
        let noPixels = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 0, pixelHeight: 0,
            byteSize: 50_000_000
        )
        #expect(SavingsEstimator.projectedByteSize(for: noDuration, preset: .balanced) == nil)
        #expect(SavingsEstimator.projectedByteSize(for: noPixels, preset: .balanced) == nil)
        #expect(!SavingsEstimator.isEstimatedToShrink(noDuration, preset: .balanced))
    }

    @Test func sourceAlreadyAtProjectedSizeSavesNothing() {
        let photo = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 1_371_686
        )
        #expect(SavingsEstimator.estimatedSavings(for: photo, preset: .balanced) == 0)
        #expect(!SavingsEstimator.isEstimatedToShrink(photo, preset: .balanced))
    }

    @Test func zeroOrNegativeSizeIsUnknown() {
        let zero = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 0
        )
        #expect(zero.knownByteSize == nil)
        #expect(SavingsEstimator.estimatedSavings(for: zero, preset: .balanced) == nil)
    }
}
