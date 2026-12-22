import Foundation
import ImageIO
import Testing
@testable import ShrinkersCore
@testable import ShrinkersEncode

private final class TrashBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var trashed: [String] = []
    var shouldFail = false

    func trash(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        if shouldFail {
            throw CocoaError(.fileWriteNoPermission)
        }
        trashed.append(url.path)
        try FileManager.default.removeItem(at: url)
    }
}

@Suite struct FolderSourceTests {
    @Test func scannerListsMediaReadOnlyAndSkipsNoise() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Weekend", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let photoA = folder.appendingPathComponent("sunset.jpg")
        let photoB = nested.appendingPathComponent("lake.jpg")
        let clip = folder.appendingPathComponent("clip.mov")
        try MediaFixture.makePhoto(at: photoA, width: 800, height: 600)
        try MediaFixture.makePhoto(at: photoB, width: 640, height: 480)
        try await MediaFixture.makeVideo(at: clip, width: 320, height: 180, fps: 30, duration: 1,
                                         bitrate: 2_000_000, withAudio: false)
        try Data("notes".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try Data("not an image".utf8).write(to: folder.appendingPathComponent("broken.jpg"))
        try Data("hidden".utf8).write(to: folder.appendingPathComponent(".hidden.jpg"))

        let before = Set((try FileManager.default.subpathsOfDirectory(atPath: folder.path)))
        let scanner = FolderLibraryScanner(root: folder)
        #expect(await scanner.currentStatus() == .granted)
        #expect(await scanner.requestAccess() == .granted)
        let assets = try await scanner.loadAll()
        let after = Set((try FileManager.default.subpathsOfDirectory(atPath: folder.path)))
        #expect(before == after)

        let names = Set(assets.map { URL(fileURLWithPath: $0.localIdentifier).lastPathComponent })
        #expect(names == ["sunset.jpg", "lake.jpg", "clip.mov"])
        #expect(assets.count == 3)

        let video = try #require(assets.first { $0.localIdentifier.hasSuffix("clip.mov") })
        #expect(video.kind == .video)
        #expect(video.pixelWidth == 320)
        #expect(video.pixelHeight == 180)
        #expect(abs(video.duration - 1.0) < 0.25)
        #expect(video.byteSize == MediaFixture.fileSize(clip))
        #expect(video.creationDate != nil)
        #expect(video.modificationDate != nil)
        #expect(video.uniformTypeIdentifier == "com.apple.quicktime-movie")

        let photo = try #require(assets.first { $0.localIdentifier.hasSuffix("sunset.jpg") })
        #expect(photo.kind == .photo)
        #expect(photo.pixelWidth == 800)
        #expect(photo.pixelHeight == 600)
        #expect(photo.byteSize == MediaFixture.fileSize(photoA))
        #expect(photo.uniformTypeIdentifier == "public.jpeg")
    }

    @Test func folderPipelineReplacesWithVerifiedCopyAndTrashesOriginal() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Weekend", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("sunset.jpg")
        try MediaFixture.makePhoto(at: original, width: 800, height: 600, quality: 1.0)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date], ofItemAtPath: original.path
        )
        let sourceSize = MediaFixture.fileSize(original)

        let assets = try await FolderLibraryScanner(root: folder).loadAll()
        let asset = try #require(assets.first)
        #expect(abs((asset.creationDate ?? .distantPast).timeIntervalSince(date)) < 1.0)

        let box = TrashBox()
        let service = FolderReplacementService(trashItem: { try box.trash($0) })
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let services = ReplacementServices(
            exporter: FolderOriginalExporter(),
            compressor: ShrinkersMediaConverter(),
            verifier: MediaVerifier(),
            metadata: service,
            photos: service,
            history: history,
            stagingRoot: staging,
            backupStore: UndoBackupStore(root: root.appendingPathComponent("Backups", isDirectory: true)),
            undoer: service,
            sourceIsFolder: true
        )
        let pipeline = ReplacementPipeline(services: services)
        let result = await pipeline.process(
            asset: asset, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: sourceSize, stagingDirectory: staging
        )

        #expect(result.isReplaced, "\(result.keptReason ?? "")")
        #expect(result.sourceBytes == sourceSize)
        let copyBytes = try #require(result.copyBytes)
        #expect(copyBytes > 0)
        #expect(copyBytes < sourceSize)

        let copyURL = folder.appendingPathComponent("sunset-shrunk.heic")
        #expect(FileManager.default.fileExists(atPath: copyURL.path))
        #expect(MediaFixture.fileSize(copyURL) == copyBytes)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(box.trashed == [original.path])

        let facts = try MediaProbe.photoFacts(at: copyURL)
        #expect(facts.pixelWidth == 800)
        #expect(facts.pixelHeight == 600)
        let copySource = try #require(CGImageSourceCreateWithURL(copyURL as CFURL, nil))
        #expect(CGImageSourceGetType(copySource) as String? == "public.heic")
        let created = try #require(try copyURL.resourceValues(forKeys: [.creationDateKey]).creationDate)
        #expect(abs(created.timeIntervalSince(date)) < 1.0)

        let entries = try history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.outcome == .replaced)
        #expect(entries.first?.sourceBytes == sourceSize)
        #expect(entries.first?.resultBytes == copyBytes)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        #expect(leftovers.isEmpty)
    }

    @Test func folderPipelineKeepsOriginalWhenTrashRefused() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Weekend", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("sunset.jpg")
        try MediaFixture.makePhoto(at: original, width: 800, height: 600, quality: 1.0)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date], ofItemAtPath: original.path
        )

        let asset = try #require(try await FolderLibraryScanner(root: folder).loadAll().first)
        let box = TrashBox()
        box.shouldFail = true
        let service = FolderReplacementService(trashItem: { try box.trash($0) })
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let services = ReplacementServices(
            exporter: FolderOriginalExporter(),
            compressor: ShrinkersMediaConverter(),
            verifier: MediaVerifier(),
            metadata: service,
            photos: service,
            history: history,
            stagingRoot: staging,
            backupStore: UndoBackupStore(root: root.appendingPathComponent("Backups", isDirectory: true)),
            undoer: service,
            sourceIsFolder: true
        )
        let result = await ReplacementPipeline(services: services).process(
            asset: asset, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: 1_000_000, stagingDirectory: staging
        )

        #expect(!result.isReplaced)
        #expect(result.keptReason?.contains("Couldn't remove the original") == true)
        #expect(FileManager.default.fileExists(atPath: original.path))
        let copyURL = folder.appendingPathComponent("sunset-shrunk.heic")
        #expect(!FileManager.default.fileExists(atPath: copyURL.path))
        let entries = try history.entries()
        #expect(entries.first?.outcome == .kept)
        #expect(entries.first?.reason?.contains("Couldn't remove the original") == true)
    }

    @Test func folderPipelineTranscodesVideoWithHEVC() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Clips", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("clip.mov")
        try await MediaFixture.makeVideo(at: original, width: 320, height: 180, fps: 30, duration: 2,
                                         bitrate: 5_000_000, withAudio: true)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date], ofItemAtPath: original.path
        )
        let sourceSize = MediaFixture.fileSize(original)

        let asset = try #require(try await FolderLibraryScanner(root: folder).loadAll().first)
        let box = TrashBox()
        let service = FolderReplacementService(trashItem: { try box.trash($0) })
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let services = ReplacementServices(
            exporter: FolderOriginalExporter(),
            compressor: ShrinkersMediaConverter(),
            verifier: MediaVerifier(),
            metadata: service,
            photos: service,
            history: history,
            stagingRoot: staging,
            backupStore: UndoBackupStore(root: root.appendingPathComponent("Backups", isDirectory: true)),
            undoer: service,
            sourceIsFolder: true
        )
        let result = await ReplacementPipeline(services: services).process(
            asset: asset, preset: .balanced, photoFormat: .heic,
            estimatedSavingsBytes: sourceSize, stagingDirectory: staging
        )

        #expect(result.isReplaced, "\(result.keptReason ?? "")")
        let copyURL = folder.appendingPathComponent("clip-shrunk.mov")
        #expect(FileManager.default.fileExists(atPath: copyURL.path))
        #expect(!FileManager.default.fileExists(atPath: original.path))
        let copyBytes = try #require(result.copyBytes)
        #expect(copyBytes < sourceSize)
        let facts = try await MediaProbe.videoFacts(at: copyURL)
        #expect(facts.pixelWidth == 320)
        #expect(facts.pixelHeight == 180)
        #expect(abs(facts.duration - 2) < 0.25)
        #expect(facts.hasAudio)
    }

    @Test func discardRemovesOnlyCopiesItCreated() async throws {
        let root = MediaFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = FolderReplacementService(trashItem: { _ in })
        let unrelated = root.appendingPathComponent("keep-me.txt")
        try Data("keep".utf8).write(to: unrelated)
        await service.discardCopy(identifier: unrelated.path)
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }
}
