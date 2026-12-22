import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import ShrinkersCore
@testable import ShrinkersEncode

@Suite struct VideoAudioAndDownscaleTests {
    private func transcode(
        _ source: URL, to output: URL, preset: Preset, overrides: EncodingOverrides = .none
    ) async throws {
        try await VideoTranscoder().transcode(
            source: source, preset: preset, overrides: overrides, to: output
        )
    }

    @Test func aacAudioIsRemuxedUnchanged() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        let output = root.appendingPathComponent("copy.mov")
        try await MediaFixture.makeVideo(
            at: source, width: 320, height: 180, fps: 30, duration: 1.5,
            bitrate: 5_000_000, withAudio: true,
            audioSampleRate: 48_000, audioChannels: 2, audioCodec: .aac
        )

        let sourceAudio = try #require(try await MediaFixture.audioFacts(at: source))
        #expect(sourceAudio.format == kAudioFormatMPEG4AAC)
        #expect(abs(sourceAudio.sampleRate - 48_000) < 1)
        #expect(sourceAudio.channels == 2)
        let sourcePayload = try await MediaFixture.audioPayloadBytes(at: source)
        #expect(!sourcePayload.isEmpty)

        try await transcode(source, to: output, preset: .balanced)

        let copyAudio = try #require(try await MediaFixture.audioFacts(at: output))
        #expect(copyAudio.format == kAudioFormatMPEG4AAC)
        #expect(abs(copyAudio.sampleRate - sourceAudio.sampleRate) < 1)
        #expect(copyAudio.channels == sourceAudio.channels)
        let copyPayload = try await MediaFixture.audioPayloadBytes(at: output)
        #expect(copyPayload == sourcePayload)
        #expect(MediaFixture.fileSize(output) < MediaFixture.fileSize(source))
    }

    @Test func explicitAudioBitrateReencodesAACAtSourceLayout() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        let output = root.appendingPathComponent("copy.mov")
        try await MediaFixture.makeVideo(
            at: source, width: 320, height: 180, fps: 30, duration: 1.5,
            bitrate: 5_000_000, withAudio: true,
            audioSampleRate: 48_000, audioChannels: 2, audioCodec: .aac
        )
        let sourcePayload = try await MediaFixture.audioPayloadBytes(at: source)

        try await transcode(
            source, to: output, preset: .balanced,
            overrides: EncodingOverrides(audioBitrate: 96_000)
        )

        let copyAudio = try #require(try await MediaFixture.audioFacts(at: output))
        #expect(copyAudio.format == kAudioFormatMPEG4AAC)
        #expect(abs(copyAudio.sampleRate - 48_000) < 1)
        #expect(copyAudio.channels == 2)
        let copyPayload = try await MediaFixture.audioPayloadBytes(at: output)
        #expect(!copyPayload.isEmpty)
        #expect(copyPayload != sourcePayload)
    }

    @Test(arguments: [1, 2])
    func nonAACAudioPreservesSourceRateAndChannels(channels: Int) async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source-\(channels).mov")
        let output = root.appendingPathComponent("copy-\(channels).mov")
        try await MediaFixture.makeVideo(
            at: source, width: 320, height: 180, fps: 30, duration: 1.5,
            bitrate: 5_000_000, withAudio: true,
            audioSampleRate: 48_000, audioChannels: channels, audioCodec: .pcm
        )
        let sourceAudio = try #require(try await MediaFixture.audioFacts(at: source))
        #expect(sourceAudio.format != kAudioFormatMPEG4AAC)
        #expect(abs(sourceAudio.sampleRate - 48_000) < 1)
        #expect(sourceAudio.channels == channels)

        try await transcode(source, to: output, preset: .balanced)

        let copyAudio = try #require(try await MediaFixture.audioFacts(at: output))
        #expect(copyAudio.format == kAudioFormatMPEG4AAC)
        #expect(abs(copyAudio.sampleRate - 48_000) < 1)
        #expect(copyAudio.channels == channels)
        #expect(MediaFixture.fileSize(output) < MediaFixture.fileSize(source))
    }

    @Test func lowRatePCMAudioEncodesAsAAC() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for (index, (rate, channels)) in [(8_000.0, 2), (22_050.0, 1)].enumerated() {
            let source = root.appendingPathComponent("old-audio-\\(index).mov")
            let output = root.appendingPathComponent("old-audio-copy-\\(index).mov")
            try await MediaFixture.makeVideo(
                at: source, width: 320, height: 180, fps: 30, duration: 1.5,
                bitrate: 5_000_000, withAudio: true,
                audioSampleRate: rate, audioChannels: channels, audioCodec: .pcm
            )
            try await transcode(source, to: output, preset: .balanced)
            let copyAudio = try #require(try await MediaFixture.audioFacts(at: output))
            #expect(copyAudio.format == kAudioFormatMPEG4AAC)
            #expect(copyAudio.channels == channels)
            #expect(MediaFixture.fileSize(output) < MediaFixture.fileSize(source))
        }
    }

    @Test func downscales4KTo1080pOnlyForSmallestWithOptIn() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("4k.mov")
        let downscaled = root.appendingPathComponent("1080p.mov")
        let kept4K = root.appendingPathComponent("4k-copy.mov")
        try await MediaFixture.makeVideo(
            at: source, width: 3840, height: 2160, fps: 5, duration: 0.4,
            bitrate: 12_000_000, withAudio: false
        )
        let sourceSize = MediaFixture.fileSize(source)
        let original = ExportedOriginal(
            url: source, kind: .video,
            uniformTypeIdentifier: "public.quicktime-movie", byteSize: sourceSize
        )

        try await transcode(
            source, to: downscaled, preset: .max,
            overrides: EncodingOverrides(downscale4KTo1080p: true)
        )
        let facts = try await MediaProbe.videoFacts(at: downscaled)
        #expect(facts.pixelWidth == 1920)
        #expect(facts.pixelHeight == 1080)
        #expect(facts.byteSize < sourceSize)
        _ = try await MediaProbe.decodeVideoFully(at: downscaled)
        let passing = await MediaVerifier().verify(
            original: original, copyURL: downscaled, kind: .video,
            downscales4KTo1080p: true
        )
        #expect(passing.passed, "\(passing.readableReason)")
        let unexpected = await MediaVerifier().verify(
            original: original, copyURL: downscaled, kind: .video,
            downscales4KTo1080p: false
        )
        #expect(!unexpected.passed)
        #expect(unexpected.failures.contains {
            if case .dimensionMismatch(3840, 2160, 1920, 1080) = $0 { return true }
            return false
        })

        // Without the opt-in, Smallest files keeps 4K dimensions.
        try await transcode(source, to: kept4K, preset: .max)
        let keptFacts = try await MediaProbe.videoFacts(at: kept4K)
        #expect(keptFacts.pixelWidth == 3840)
        #expect(keptFacts.pixelHeight == 2160)
        let keptVerification = await MediaVerifier().verify(
            original: original, copyURL: kept4K, kind: .video,
            downscales4KTo1080p: true
        )
        #expect(!keptVerification.passed)
    }
}
