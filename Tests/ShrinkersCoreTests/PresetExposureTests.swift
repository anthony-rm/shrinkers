import Testing
@testable import ShrinkersCore

@Suite struct PresetExposureTests {
    @Test func presetsExposeConcreteTargetsAt4K30() {
        #expect(EncodingTargets.photoQuality(preset: .keep4K) == 0.90)
        #expect(EncodingTargets.photoQuality(preset: .balanced) == 0.80)
        #expect(EncodingTargets.photoQuality(preset: .max) == 0.65)

        #expect(EncodingTargets.videoBitrate(preset: .keep4K, pixelWidth: 3840, pixelHeight: 2160, framesPerSecond: 30) == 12_441_600)
        #expect(EncodingTargets.videoBitrate(preset: .balanced, pixelWidth: 3840, pixelHeight: 2160, framesPerSecond: 30) == 6_967_296)
        #expect(EncodingTargets.videoBitrate(preset: .max, pixelWidth: 3840, pixelHeight: 2160, framesPerSecond: 30) == 3_483_648)
    }

    @Test func historyCompatibleRawValuesStayStable() {
        #expect(Preset.allCases.map(\.rawValue) == ["keep4K", "balanced", "max"])
    }
}
