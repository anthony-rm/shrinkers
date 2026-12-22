import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import ShrinkersCore
@testable import ShrinkersEncode

@Suite struct LivePhotoEncoderTests {
    private func makeLiveSource(
        in root: URL,
        width: Int = 640,
        height: Int = 360
    ) async throws -> ExportedOriginal {
        let stillURL = root.appendingPathComponent("original.jpg")
        let motionURL = root.appendingPathComponent("original.mov")
        try MediaFixture.makePhoto(at: stillURL, width: 1200, height: 900, quality: 0.98)
        try await MediaFixture.makeVideo(
            at: motionURL, width: width, height: height, fps: 30, duration: 1.2,
            bitrate: 8_000_000, withAudio: false
        )
        let stillBytes = MediaFixture.fileSize(stillURL)
        let motionBytes = MediaFixture.fileSize(motionURL)
        return ExportedOriginal(
            url: stillURL, kind: .livePhoto, uniformTypeIdentifier: "public.jpeg",
            byteSize: stillBytes + motionBytes,
            pairedVideoURL: motionURL,
            pairedVideoTypeIdentifier: "com.apple.quicktime-movie",
            pairedVideoByteSize: motionBytes
        )
    }

    private func asset(for original: ExportedOriginal) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: "live-1",
            pixelWidth: 1200, pixelHeight: 900,
            isLivePhoto: true, byteSize: original.byteSize,
            uniformTypeIdentifier: "public.jpeg"
        )
    }

    @Test func extractsAFrameAtTheVideoOrientedSize() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try await makeLiveSource(in: root)
        let facts = try await MediaProbe.videoFacts(at: original.pairedVideoURL!)
        let frame = try await LivePhotoFrameExtractor.frame(
            at: 0.5, from: original.pairedVideoURL!
        )
        #expect(frame.image.width == facts.pixelWidth)
        #expect(frame.image.height == facts.pixelHeight)
        #expect(frame.actualTime >= 0)
    }

    @Test(arguments: [
        LivePhotoPlan(action: .convertToStill),
        LivePhotoPlan(action: .convertToStill, stillFrameTime: 0.6),
        LivePhotoPlan(action: .compressLivePhoto),
        LivePhotoPlan(action: .compressLivePhoto, stillFrameTime: 0.6),
    ])
    func encodesAndVerifiesLivePhotoActions(plan: LivePhotoPlan) async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try await makeLiveSource(in: root)
        let still = root.appendingPathComponent("copy.heic")
        let motion = plan.action == .compressLivePhoto
            ? root.appendingPathComponent("copy-motion.mov")
            : nil
        try await ShrinkersMediaConverter().compressLivePhoto(
            original: original, asset: asset(for: original), preset: .balanced,
            overrides: .none, photoFormat: .heic, plan: plan,
            stillOutputURL: still, motionOutputURL: motion
        )
        #expect(FileManager.default.fileExists(atPath: still.path))
        #expect(motion.map { FileManager.default.fileExists(atPath: $0.path) } ?? true)

        let report = await MediaVerifier().verifyLivePhoto(
            original: original, copyURL: still, motionCopyURL: motion, plan: plan
        )
        #expect(report.passed, "\(report.failures)")
        let copyFacts = try #require(report.copy)
        if plan.stillFrameTime == nil {
            #expect(copyFacts.pixelWidth == 1200)
            #expect(copyFacts.pixelHeight == 900)
        } else {
            #expect(copyFacts.pixelWidth == 640)
            #expect(copyFacts.pixelHeight == 360)
        }
        if plan.action == .compressLivePhoto {
            let copyMotion = try await MediaProbe.videoFacts(at: try #require(motion))
            let originalMotion = try await MediaProbe.videoFacts(at: original.pairedVideoURL!)
            #expect(copyMotion.pixelWidth == originalMotion.pixelWidth)
            #expect(copyMotion.pixelHeight == originalMotion.pixelHeight)
            #expect(abs(copyMotion.duration - originalMotion.duration) <= VerificationRules.durationTolerance)
        }
    }

    @Test func editedLivePhotoIsRefused() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try await makeLiveSource(in: root)
        var edited = asset(for: original)
        edited.hasAdjustments = true
        await #expect(throws: ReplacementError.self) {
            try await ShrinkersMediaConverter().compressLivePhoto(
                original: original, asset: edited, preset: .balanced,
                overrides: .none, photoFormat: .heic,
                plan: LivePhotoPlan(action: .convertToStill),
                stillOutputURL: root.appendingPathComponent("copy.heic"),
                motionOutputURL: nil
            )
        }
    }
}
