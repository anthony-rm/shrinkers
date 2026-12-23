import Foundation
import Testing
@testable import ShrinkersEncode
@testable import ShrinkersCore

@Suite struct VideoTrimEncodeTests {
    @Test func trimsAVideoToTheChosenRangeKeepingAudioAndFraming() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        try await MediaFixture.makeVideo(
            at: source, width: 320, height: 180, fps: 30, duration: 4.0,
            bitrate: 2_000_000, withAudio: true
        )
        let sourceSize = MediaFixture.fileSize(source)
        let asset = AssetSnapshot(
            localIdentifier: "v", pixelWidth: 320, pixelHeight: 180, isVideo: true,
            duration: 4.0, byteSize: sourceSize, uniformTypeIdentifier: "public.quicktime-movie"
        )
        let original = ExportedOriginal(
            url: source, kind: .video,
            uniformTypeIdentifier: "public.quicktime-movie", byteSize: sourceSize
        )
        let copy = root.appendingPathComponent("trimmed.mov")
        let range = TrimRange(start: 1.0, duration: 1.5)

        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .balanced, overrides: .none,
            photoFormat: .heic, trimRange: range, outputURL: copy
        )

        let facts = try await MediaProbe.videoFacts(at: copy)
        #expect(abs(facts.duration - 1.5) <= 0.2, "copy lasted \(facts.duration)s")
        #expect(facts.pixelWidth == 320)
        #expect(facts.pixelHeight == 180)
        #expect(facts.hasAudio)
        #expect(facts.byteSize < sourceSize)
        try await MediaProbe.decodeVideoFully(at: copy)

        // Verification accepts the copy only when told about the trimmed length.
        let verifier = MediaVerifier()
        let accepted = await verifier.verify(
            original: original, copyURL: copy, kind: .video,
            downscales4KTo1080p: false, photoDownscalesTo12MP: false,
            expectedDuration: range.duration
        )
        #expect(accepted.passed, "\(accepted.readableReason)")
        let untold = await verifier.verify(
            original: original, copyURL: copy, kind: .video,
            downscales4KTo1080p: false, photoDownscalesTo12MP: false,
            expectedDuration: nil
        )
        #expect(!untold.passed)
        #expect(untold.failures.contains {
            if case .durationMismatch = $0 { return true }
            return false
        })
    }

    @Test func rejectsAnInvalidTrimRange() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        try await MediaFixture.makeVideo(at: source, duration: 1.0, withAudio: false)
        let copy = root.appendingPathComponent("trimmed.mov")
        await #expect(throws: VideoTranscodeError.self) {
            try await VideoTranscoder().transcode(
                source: source, preset: .balanced, to: copy,
                trimRange: TrimRange(start: 0, duration: 1.0)
            )
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }
}
