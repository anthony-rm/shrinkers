import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import ShrinkersCore
@testable import ShrinkersEncode

@Suite struct EncodeOverridesTests {
    @Test func h264OverrideProducesPlayableCopy() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        try await MediaFixture.makeVideo(at: source, width: 320, height: 180, fps: 30,
                                         duration: 2, bitrate: 5_000_000, withAudio: true)
        let output = root.appendingPathComponent("copy.mov")
        let sourceSize = MediaFixture.fileSize(source)

        try await VideoTranscoder().transcode(
            source: source, preset: .balanced,
            overrides: EncodingOverrides(
                videoBitsPerPixelPerFrame: 0.022, keyFrameIntervalSeconds: 1,
                audioBitrate: 128_000, videoCodec: .h264
            ),
            to: output
        )

        let copySize = MediaFixture.fileSize(output)
        #expect(copySize > 0)
        #expect(copySize < sourceSize)

        let facts = try await MediaProbe.videoFacts(at: output)
        #expect(facts.pixelWidth == 320)
        #expect(facts.pixelHeight == 180)
        #expect(abs(facts.duration - 2) < 0.25)
        #expect(facts.hasAudio)

        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let formats = try await track.load(.formatDescriptions)
        let format = try #require(formats.first)
        let subType = CMFormatDescriptionGetMediaSubType(format)
        #expect(subType == kCMVideoCodecType_H264)

        let original = ExportedOriginal(
            url: source, kind: .video,
            uniformTypeIdentifier: "public.quicktime-movie", byteSize: sourceSize
        )
        let verification = await MediaVerifier().verify(original: original, copyURL: output, kind: .video)
        #expect(verification.passed, "\(verification.readableReason)")
    }

    @Test func photoQualityOverrideChangesCopySize() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.jpg")
        try MediaFixture.makePhoto(at: source, width: 800, height: 600, quality: 1.0)
        let high = root.appendingPathComponent("high.jpg")
        let low = root.appendingPathComponent("low.jpg")

        try PhotoTranscoder().transcode(
            source: source, sourceTypeIdentifier: "public.jpeg", format: .jpeg,
            preset: .balanced, overrides: .none, outputURL: high
        )
        try PhotoTranscoder().transcode(
            source: source, sourceTypeIdentifier: "public.jpeg", format: .jpeg,
            preset: .balanced, overrides: EncodingOverrides(photoQuality: 0.35), outputURL: low
        )
        let highSize = MediaFixture.fileSize(high)
        let lowSize = MediaFixture.fileSize(low)
        #expect(lowSize > 0)
        #expect(lowSize < highSize)
        #expect(try MediaProbe.decodePhotoFully(at: low).width == 800)
        #expect(try MediaProbe.decodePhotoFully(at: low).height == 600)
    }

    @Test func videoBitrateOverrideChangesCopySize() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mov")
        try await MediaFixture.makeVideo(at: source, width: 640, height: 360, fps: 30,
                                         duration: 2, bitrate: 6_000_000, withAudio: true)
        let low = root.appendingPathComponent("low.mov")
        let high = root.appendingPathComponent("high.mov")

        try await VideoTranscoder().transcode(
            source: source, preset: .balanced,
            overrides: EncodingOverrides(videoBitsPerPixelPerFrame: 0.008), to: low
        )
        try await VideoTranscoder().transcode(
            source: source, preset: .balanced,
            overrides: EncodingOverrides(videoBitsPerPixelPerFrame: 0.080), to: high
        )
        let lowSize = MediaFixture.fileSize(low)
        let highSize = MediaFixture.fileSize(high)
        #expect(lowSize > 0)
        #expect(highSize > lowSize)
        #expect(highSize < MediaFixture.fileSize(source))
    }

    @Test func fileTypePresetsStillWorkWithoutOverrides() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.heic")
        try MediaFixture.makePhoto(at: source, width: 640, height: 480, quality: 0.95)
        let output = root.appendingPathComponent("copy.heic")
        let size = MediaFixture.fileSize(source)
        let original = ExportedOriginal(
            url: source, kind: .photo, uniformTypeIdentifier: "public.heic", byteSize: size
        )
        let asset = AssetSnapshot(
            localIdentifier: "p", pixelWidth: 640, pixelHeight: 480,
            byteSize: size, uniformTypeIdentifier: "public.heic"
        )
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: .balanced, overrides: .none,
            photoFormat: .heic, outputURL: output
        )
        let copySize = MediaFixture.fileSize(output)
        #expect(copySize > 0)
        #expect(copySize < size)
        let facts = try MediaProbe.photoFacts(at: output)
        #expect(facts.pixelWidth == 640)
        #expect(facts.pixelHeight == 480)
    }
}

@Suite struct FolderUndoTests {
    private final class TrashBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var trashed: [String] = []

        func trash(_ url: URL) throws {
            lock.lock()
            trashed.append(url.path)
            lock.unlock()
            try FileManager.default.removeItem(at: url)
        }
    }

    private func makeFixture(root: URL, box: TrashBox, folder: URL) throws -> (FolderReplacementService, ReplacementServices, HistoryLog) {
        let service = FolderReplacementService(trashItem: { try box.trash($0) })
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = ReplacementServices(
            exporter: FolderOriginalExporter(),
            compressor: ShrinkersMediaConverter(),
            verifier: MediaVerifier(),
            metadata: service,
            photos: service,
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true),
            backupStore: UndoBackupStore(root: root.appendingPathComponent("Backups", isDirectory: true)),
            undoer: service,
            sourceIsFolder: true
        )
        return (service, services, history)
    }

    @Test func folderUndoRestoresOriginalAndTrashesCopy() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("sunset.jpg")
        try MediaFixture.makePhoto(at: original, width: 800, height: 600, quality: 1.0)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date], ofItemAtPath: original.path
        )
        let sourceSize = MediaFixture.fileSize(original)
        let box = TrashBox()
        let (service, services, history) = try makeFixture(root: root, box: box, folder: folder)

        let asset = try #require(try await FolderLibraryScanner(root: folder).loadAll().first)
        let result = await ReplacementPipeline(services: services).process(
            asset: asset, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: sourceSize,
            stagingDirectory: root.appendingPathComponent("Staging", isDirectory: true)
        )
        #expect(result.isReplaced, "\(result.keptReason ?? "")")
        let copyURL = folder.appendingPathComponent("sunset-shrunk.heic")
        #expect(FileManager.default.fileExists(atPath: copyURL.path))
        #expect(!FileManager.default.fileExists(atPath: original.path))

        let entry = try #require(history.entries().first)
        #expect(entry.outcome == .replaced)
        let backupPath = try #require(entry.undo?.backupPath)
        #expect(FileManager.default.fileExists(atPath: backupPath))

        let outcome = await service.undo(entry)
        #expect(outcome == .restored(restoredIdentifier: original.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(MediaFixture.fileSize(original) == sourceSize)
        #expect(!FileManager.default.fileExists(atPath: copyURL.path))
        #expect(box.trashed.contains(copyURL.path))
        let created = try #require(
            try original.resourceValues(forKeys: [.creationDateKey]).creationDate
        )
        #expect(abs(created.timeIntervalSince(date)) < 2.0)
    }

    @Test func folderUndoFailsWhenBackupIsMissing() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("sunset.jpg")
        try MediaFixture.makePhoto(at: original, width: 800, height: 600, quality: 1.0)
        let box = TrashBox()
        let (service, services, history) = try makeFixture(root: root, box: box, folder: folder)
        let asset = try #require(try await FolderLibraryScanner(root: folder).loadAll().first)
        let result = await ReplacementPipeline(services: services).process(
            asset: asset, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 1_000_000,
            stagingDirectory: root.appendingPathComponent("Staging", isDirectory: true)
        )
        #expect(result.isReplaced)
        let entry = try #require(history.entries().first)
        let backupPath = try #require(entry.undo?.backupPath)
        try FileManager.default.removeItem(atPath: backupPath)

        let outcome = await service.undo(entry)
        guard case .failed(let message) = outcome else {
            Issue.record("Expected undo to fail without a backup")
            return
        }
        #expect(message.contains("no longer available"))
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sunset-shrunk.heic").path))
    }
}
