import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ShrinkersCore
import ShrinkersEncode
import UniformTypeIdentifiers

/// `--demo` (straight to the report) and scene flags so every screen can be
/// launched and screenshotted without touching Photos:
///   --demo-onboarding  stop before the first scan
///   --demo-history     open the History sheet
///   --demo-settings    open the Compression settings sheet
///   --demo-compress    compress the focused photo into the stage comparison
///   --demo-compare     with --demo-compress, also open the comparison full
///                      screen
///   --demo-focused-preview  alias for --demo-compress
///   --demo-keep        keep the focused photo
///   --demo-commit      compress, mark Replace and commit the focused photo
///   --demo-disclosure  compress and mark an edited video, stop on the
///                      disclosure sheet
///   --demo-delete      show the delete confirmation for the focused item
///   --demo-live        focus the demo Live Photo in the stage
///   --demo-fast        enable fast mode (background queue, Compress all,
///                      one-pass Replace)
@MainActor
enum DemoMode {
    static var isActive = false
    static var onboardingOnly = false
    static var openCompress = false
    static var openDisclosure = false
    static var openHistory = false
    static var openSettings = false
    static var openDelete = false
    static var openCompare = false
    static var openFocusedPreview = false
    static var openKeep = false
    static var openCommit = false
    static var openLivePhoto = false
    static var sideBySideComparison = false
    static var fastMode = false
    static var didApplyScene = false
    static var snapshotDirectory: URL?

    static func configure(from arguments: [String]) {
        if let inline = arguments.first(where: { $0.hasPrefix("--demo-snapshot=") }) {
            snapshotDirectory = URL(fileURLWithPath: String(inline.dropFirst("--demo-snapshot=".count)), isDirectory: true)
        } else if let index = arguments.firstIndex(of: "--demo-snapshot"), index + 1 < arguments.count {
            snapshotDirectory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        } else {
            snapshotDirectory = nil
        }
        openCompress = arguments.contains("--demo-compress")
        openDisclosure = arguments.contains("--demo-disclosure")
        openCompare = arguments.contains("--demo-compare")
        openFocusedPreview = arguments.contains("--demo-focused-preview")
        openKeep = arguments.contains("--demo-keep")
        openCommit = arguments.contains("--demo-commit")
        openHistory = arguments.contains("--demo-history")
        openSettings = arguments.contains("--demo-settings")
        openDelete = arguments.contains("--demo-delete")
        openLivePhoto = arguments.contains("--demo-live")
        sideBySideComparison = arguments.contains("--demo-side-by-side")
        fastMode = arguments.contains("--demo-fast")
        onboardingOnly = arguments.contains("--demo-onboarding")
        isActive = snapshotDirectory != nil
            || arguments.contains("--demo")
            || arguments.contains("--demo-onboarding")
            || sideBySideComparison
            || fastMode
            || openCompress
            || openDisclosure
            || openCompare
            || openFocusedPreview
            || openKeep
            || openCommit
            || openHistory
            || openSettings
            || openDelete
            || openLivePhoto
        didApplyScene = false
    }

    static func applySceneIfNeeded(phase: ShrinkersFlow.Phase, model: ShrinkersFlow) {
        guard phase == .report, !didApplyScene else { return }
        didApplyScene = true
        if openHistory {
            model.showHistory()
        } else if openSettings {
            model.settingsPresented = true
        } else if openDelete {
            if let asset = model.report?.assets.first(where: { $0.knownByteSize != nil }) {
                model.focus(on: asset)
                model.requestDeletion(of: asset)
            }
        } else if openLivePhoto {
            if let live = model.report?.assets.first(where: { $0.kind == .livePhoto && !$0.hasAdjustments }) {
                model.focus(on: live)
            }
        } else if openKeep {
            if let photo = model.report?.assets.first(where: { $0.kind == .photo && !$0.hasAdjustments }) {
                model.focus(on: photo)
            }
            model.keepFocused()
        } else if openDisclosure {
            if let video = model.report?.assets.first(where: { $0.kind == .video && $0.hasAdjustments }) {
                model.focus(on: video)
            }
            Task {
                await model.compressFocused()
                model.markFocusedForReplacement()
                await model.requestCommit()
            }
        } else if openCompress || openFocusedPreview || openCompare || openCommit {
            if let photo = model.report?.assets.first(where: { $0.kind == .photo && !$0.hasAdjustments }) {
                model.focus(on: photo)
            }
            Task {
                await model.compressFocused()
                if openCompare { model.openFullScreenComparison() }
                if openCommit {
                    model.markFocusedForReplacement()
                    await model.requestCommit()
                }
            }
        }
    }

    @MainActor
    static func makeDemoFlow() -> ShrinkersFlow {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShrinkersDemo", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        seedHistory(history)
        let store = DemoStore(assets: DemoStore.makeAssets())
        let adapter = DemoLibraryAdapter(store: store, status: onboardingOnly ? .notDetermined : .granted)
        let services = DemoReplacement.makeServices(
            store: store,
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true)
        )
        let flow = ShrinkersFlow(access: adapter, loader: adapter, services: services, sessionStore: nil)
        if sideBySideComparison {
            flow.comparisonStyle = .sideBySide
        }
        if fastMode {
            flow.fastMode = true
        }
        return flow
    }

    private static func seedHistory(_ history: HistoryLog) {
        let now = Date()
        let entries = [
            HistoryEntry(
                completedAt: now.addingTimeInterval(-86_400), assetIdentifier: "demo-seed-video",
                kind: "video", preset: "balanced", sourceBytes: 412_000_000, resultBytes: 46_300_000,
                outcome: .replaced, copyIdentifier: "demo-seed-copy",
                pixelWidth: 3840, pixelHeight: 2160, duration: 54
            ),
            HistoryEntry(
                completedAt: now.addingTimeInterval(-86_400 + 600), assetIdentifier: "demo-seed-photo",
                kind: "photo", preset: "balanced", sourceBytes: 18_400_000, resultBytes: 3_100_000,
                outcome: .replaced, copyIdentifier: "demo-seed-copy-2",
                pixelWidth: 4032, pixelHeight: 3024
            ),
            HistoryEntry(
                completedAt: now.addingTimeInterval(-3_600), assetIdentifier: "demo-seed-kept",
                kind: "photo", preset: "max", sourceBytes: 24_000_000, resultBytes: 24_000_000,
                outcome: .kept, reason: localized("The original changed while it was being compressed."),
                pixelWidth: 8064, pixelHeight: 6048
            ),
        ]
        for entry in entries {
            try? history.append(entry)
        }
    }

    private static let previewLock = NSLock()
    private static var previewVideoTask: Task<URL?, Never>?
    private static var previewPhotoURL: URL?
    private static var previewLiveMotionURL: URL?

    private static func withPreviewLock<T>(_ body: () throws -> T) rethrows -> T {
        previewLock.lock()
        defer { previewLock.unlock() }
        return try body()
    }

    /// Synthetic motion clip for the demo Live Photo picker.
    static func liveMotionPreviewFile() async -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShrinkersDemo/Preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("preview-live.mov")
        if let cached = withPreviewLock({ previewLiveMotionURL }) {
            return cached
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? await DemoMedia.writeVideo(to: url)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        withPreviewLock { previewLiveMotionURL = url }
        return url
    }

    /// Synthetic local media for the main-window preview stage in demo mode,
    /// so the screens work without touching Photos.
    static func previewFile(for asset: AssetSnapshot) async -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShrinkersDemo/Preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if asset.kind == .video {
            let task: Task<URL?, Never> = withPreviewLock {
                if let existing = previewVideoTask { return existing }
                let fresh = Task<URL?, Never> {
                    let url = directory.appendingPathComponent("preview-video.mov")
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try? await DemoMedia.writeVideo(to: url)
                    }
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }
                previewVideoTask = fresh
                return fresh
            }
            return await task.value
        }
        if let cached = withPreviewLock({ previewPhotoURL }) { return cached }
        let url = directory.appendingPathComponent("preview-photo.jpg")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? DemoMedia.writePhoto(to: url)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        withPreviewLock { previewPhotoURL = url }
        return url
    }
}

/// Shared in-memory library for demo mode. Read/write only to this array;
/// never Photos, never disk apart from the demo staging folder.
final class DemoStore: @unchecked Sendable {
    private let lock = NSLock()
    private var assets: [AssetSnapshot]
    private var deletedAssets: [String: AssetSnapshot] = [:]
    private var copyMetadata: [String: ItemMetadata] = [:]
    private var copyCounter = 0
    private let albums = [AlbumMembership(id: "demo-album-weekend", title: "Weekend")]

    init(assets: [AssetSnapshot]) {
        self.assets = assets
    }

    func allAssets() -> [AssetSnapshot] {
        lock.withLock { assets }
    }

    func metadata(for asset: AssetSnapshot) -> ItemMetadata {
        lock.withLock {
            if let stored = copyMetadata[asset.localIdentifier] { return stored }
            return ItemMetadata(
                creationDate: asset.creationDate,
                location: nil,
                isFavorite: asset.isFavorite,
                isHidden: asset.isHidden,
                hasAdjustments: asset.hasAdjustments,
                modificationDate: asset.modificationDate,
                albums: albums,
                title: "",
                caption: "",
                keywords: []
            )
        }
    }

    func storedMetadata(for identifier: String) -> ItemMetadata? {
        lock.withLock { copyMetadata[identifier] }
    }

    func createCopy(
        context: ReplacementContext, byteSize: Int64, typeIdentifier: String,
        pixelWidth: Int, pixelHeight: Int
    ) -> String {
        lock.withLock {
            copyCounter += 1
            let identifier = "demo-copy-\(copyCounter)"
            var copy = context.original
            copy.localIdentifier = identifier
            copy.byteSize = byteSize
            copy.hasAdjustments = false
            copy.modificationDate = Date()
            copy.uniformTypeIdentifier = typeIdentifier
            copy.isLivePhoto = context.kind == .livePhoto
            copy.isVideo = context.kind == .video
            copy.pixelWidth = pixelWidth
            copy.pixelHeight = pixelHeight
            copyMetadata[identifier] = context.metadata
            assets.append(copy)
            return identifier
        }
    }

    func asset(for identifier: String) -> AssetSnapshot? {
        lock.withLock { assets.first(where: { $0.localIdentifier == identifier }) }
    }

    func liveState(for identifier: String) -> LiveOriginalState? {
        lock.withLock {
            guard let asset = assets.first(where: { $0.localIdentifier == identifier }) else { return nil }
            return LiveOriginalState(
                exists: true,
                modificationDate: asset.modificationDate,
                isFavorite: asset.isFavorite,
                hasAdjustments: asset.hasAdjustments,
                isHidden: asset.isHidden
            )
        }
    }

    func delete(identifiers: [String]) -> DeletionOutcome {
        lock.withLock {
            let existing = Set(assets.map(\.localIdentifier))
            let deleted = identifiers.filter { existing.contains($0) }
            let gone = Set(deleted)
            for asset in assets where gone.contains(asset.localIdentifier) {
                deletedAssets[asset.localIdentifier] = asset
            }
            assets.removeAll { gone.contains($0.localIdentifier) }
            return DeletionOutcome(deleted: deleted, failed: [:])
        }
    }

    func undo(entry: HistoryEntry) -> UndoOutcome {
        lock.withLock {
            guard entry.outcome == .replaced, let copyID = entry.copyIdentifier else {
                return .failed(localized("This entry can't be undone."))
            }
            guard assets.contains(where: { $0.localIdentifier == copyID }) else {
                return .failed(localized("The compressed copy is no longer in the library."))
            }
            guard let original = deletedAssets[entry.assetIdentifier] else {
                return .failed(localized("The original backup is no longer available."))
            }
            assets.removeAll { $0.localIdentifier == copyID }
            copyMetadata.removeValue(forKey: copyID)
            deletedAssets.removeValue(forKey: entry.assetIdentifier)
            assets.append(original)
            return .restored(restoredIdentifier: original.localIdentifier)
        }
    }

    func discard(identifier: String) {
        lock.withLock {
            assets.removeAll { $0.localIdentifier == identifier }
            copyMetadata.removeValue(forKey: identifier)
        }
    }

    static func makeAssets() -> [AssetSnapshot] {
        let base = Date(timeIntervalSince1970: 1_766_300_000)
        var assets: [AssetSnapshot] = []

        let videos: [(String, Int, Int, TimeInterval, Int64, Double, Bool, Bool)] = [
            ("demo-video-1", 3840, 2160, 63, mb(480), 2 * 3600, false, false),
            ("demo-video-2", 3840, 2160, 21, mb(212), 86_400, true, false),
            ("demo-video-3", 1920, 1080, 104, mb(164), 2 * 86_400, false, true),
            ("demo-video-4", 3840, 2160, 7, mb(96), 3 * 86_400, false, false),
            ("demo-video-5", 1920, 1080, 15, mb(28), 4 * 86_400, false, false),
            ("demo-video-6", 3840, 2160, 4, mb(42), 5 * 86_400, false, false),
        ]
        for (id, width, height, duration, size, age, favorite, edited) in videos {
            assets.append(AssetSnapshot(
                localIdentifier: id,
                creationDate: base.addingTimeInterval(-age),
                pixelWidth: width, pixelHeight: height,
                isVideo: true, duration: duration,
                isFavorite: favorite, hasAdjustments: edited,
                byteSize: size,
                modificationDate: base.addingTimeInterval(-age + 120),
                uniformTypeIdentifier: "public.quicktime-movie"
            ))
        }

        let photos: [(String, Int, Int, Int64, Double, Bool, Bool)] = [
            ("demo-photo-1", 8064, 6048, mb(24), 6 * 86_400, false, false),
            ("demo-photo-2", 4032, 3024, mb(14), 7 * 86_400, false, false),
            ("demo-photo-3", 4032, 3024, mb(9), 8 * 86_400, false, true),
            ("demo-photo-4", 3024, 4032, mb(6.2), 9 * 86_400, true, false),
            ("demo-photo-5", 2048, 1536, mb(2.4), 10 * 86_400, false, false),
        ]
        for (id, width, height, size, age, favorite, edited) in photos {
            assets.append(AssetSnapshot(
                localIdentifier: id,
                creationDate: base.addingTimeInterval(-age),
                pixelWidth: width, pixelHeight: height,
                isFavorite: favorite, hasAdjustments: edited,
                byteSize: size,
                modificationDate: base.addingTimeInterval(-age + 120),
                uniformTypeIdentifier: "public.heic"
            ))
        }

        assets.append(AssetSnapshot(
            localIdentifier: "demo-live-1",
            creationDate: base.addingTimeInterval(-11 * 86_400),
            pixelWidth: 4032, pixelHeight: 3024,
            isLivePhoto: true, byteSize: mb(21),
            modificationDate: base.addingTimeInterval(-11 * 86_400 + 120),
            uniformTypeIdentifier: "public.heic"
        ))

        assets.append(AssetSnapshot(
            localIdentifier: "demo-photo-unknown",
            creationDate: base.addingTimeInterval(-12 * 86_400),
            pixelWidth: 4032, pixelHeight: 3024,
            byteSize: nil,
            modificationDate: base.addingTimeInterval(-12 * 86_400 + 120),
            uniformTypeIdentifier: "public.heic"
        ))
        return assets
    }

    private static func mb(_ value: Double) -> Int64 {
        Int64(value * 1_000_000)
    }
}

final class DemoLibraryAdapter: LibraryLoader, LibraryAccess, @unchecked Sendable {
    private let store: DemoStore
    private let status: LibraryAccessStatus

    init(store: DemoStore, status: LibraryAccessStatus) {
        self.store = store
        self.status = status
    }

    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { status == .notDetermined ? .granted : status }
    func loadAll() async throws -> [AssetSnapshot] { store.allAssets() }
}

enum DemoReplacement {
    static func makeServices(store: DemoStore, history: HistoryLog, stagingRoot: URL) -> ReplacementServices {
        let photos = DemoPhotosService(store: store)
        return ReplacementServices(
            exporter: DemoExporter(),
            compressor: DemoCompressor(),
            verifier: DemoVerifier(),
            metadata: DemoMetadataProvider(store: store),
            photos: photos,
            history: history,
            stagingRoot: stagingRoot,
            backupStore: UndoBackupStore(
                root: stagingRoot.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
            ),
            undoer: photos
        )
    }
}

private struct DemoExporter: OriginalExporting {
    func exportOriginal(for asset: AssetSnapshot, into directory: URL) async throws -> ExportedOriginal {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if asset.kind == .video {
            let url = directory.appendingPathComponent("original.mov")
            try await DemoMedia.writeVideo(to: url)
            DemoAssetFacts.record(url: url, asset: asset)
            return ExportedOriginal(
                url: url, kind: .video,
                uniformTypeIdentifier: "com.apple.quicktime-movie",
                byteSize: asset.knownByteSize ?? DemoMedia.fileSize(url)
            )
        }
        let url = directory.appendingPathComponent("original.jpg")
        try DemoMedia.writePhoto(to: url)
        DemoAssetFacts.record(url: url, asset: asset)
        if asset.kind == .livePhoto {
            let motionURL = directory.appendingPathComponent("original-motion.mov")
            try await DemoMedia.writeVideo(to: motionURL)
            let stillBytes = DemoMedia.fileSize(url)
            let motionBytes = DemoMedia.fileSize(motionURL)
            return ExportedOriginal(
                url: url, kind: .livePhoto,
                uniformTypeIdentifier: "public.jpeg",
                byteSize: stillBytes + motionBytes,
                pairedVideoURL: motionURL,
                pairedVideoTypeIdentifier: "com.apple.quicktime-movie",
                pairedVideoByteSize: motionBytes
            )
        }
        return ExportedOriginal(
            url: url, kind: .photo,
            uniformTypeIdentifier: "public.jpeg",
            byteSize: asset.knownByteSize ?? DemoMedia.fileSize(url)
        )
    }
}

private struct DemoCompressor: MediaCompressing {
    func compress(
        original: ExportedOriginal, asset: AssetSnapshot, preset: Preset,
        overrides: EncodingOverrides, photoFormat: PhotoOutputFormat,
        trimRange: TrimRange?, outputURL: URL
    ) async throws {
        try? await Task.sleep(nanoseconds: 180_000_000)
        guard asset.kind != .livePhoto else {
            throw ReplacementError.compressFailed(localized("Live Photos are skipped."))
        }
        // The generated demo clip is much shorter than the advertised demo
        // duration; trim the same share of the real clip so the sheet's
        // range still maps onto the fixture.
        var encodeRange = trimRange
        if let trimRange, asset.kind == .video, asset.duration > 0,
           let resolved = trimRange.resolved(forTotalDuration: asset.duration) {
            let actual = (try? await AVURLAsset(url: original.url).load(.duration).seconds) ?? 0
            if actual >= TrimRange.minimumDuration * 2 {
                let start = resolved.start / asset.duration * actual
                let span = resolved.duration / asset.duration * actual
                let mappedStart = min(start, actual - TrimRange.minimumDuration - 0.05)
                let mappedSpan = max(TrimRange.minimumDuration, min(span, actual - mappedStart))
                encodeRange = TrimRange(start: mappedStart, duration: mappedSpan)
            }
        }
        try await ShrinkersMediaConverter().compress(
            original: original, asset: asset, preset: preset, overrides: overrides,
            photoFormat: photoFormat, trimRange: encodeRange, outputURL: outputURL
        )
    }

    func compressLivePhoto(
        original: ExportedOriginal, asset: AssetSnapshot, preset: Preset,
        overrides: EncodingOverrides, photoFormat: PhotoOutputFormat,
        plan: LivePhotoPlan, stillOutputURL: URL, motionOutputURL: URL?
    ) async throws {
        guard asset.kind == .livePhoto, !asset.hasAdjustments else {
            throw ReplacementError.compressFailed(localized("Edited Live Photos are skipped."))
        }
        try await ShrinkersMediaConverter().compressLivePhoto(
            original: original, asset: asset, preset: preset, overrides: overrides,
            photoFormat: photoFormat, plan: plan,
            stillOutputURL: stillOutputURL, motionOutputURL: motionOutputURL
        )
    }
}

private struct DemoVerifier: CopyVerifying {
    func verify(original: ExportedOriginal, copyURL: URL, kind: MediaKind) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: false, photoDownscalesTo12MP: false
        )
    }

    func verify(
        original: ExportedOriginal, copyURL: URL, kind: MediaKind,
        downscales4KTo1080p: Bool
    ) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p, photoDownscalesTo12MP: false
        )
    }

    func verify(
        original: ExportedOriginal, copyURL: URL, kind: MediaKind,
        downscales4KTo1080p: Bool, photoDownscalesTo12MP: Bool
    ) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p, photoDownscalesTo12MP: photoDownscalesTo12MP,
            expectedDuration: nil
        )
    }

    func verify(
        original: ExportedOriginal, copyURL: URL, kind: MediaKind,
        downscales4KTo1080p: Bool, photoDownscalesTo12MP: Bool, expectedDuration: TimeInterval?
    ) async -> VerificationReport {
        let source = max(2, original.byteSize)
        let copyBytes = max(1, min(source - 1, source * 3 / 25))
        let recorded = DemoAssetFacts.facts(for: original.url)
        let isVideo = kind == .video
        let width = recorded?.width ?? (isVideo ? 3840 : 4032)
        let height = recorded?.height ?? (isVideo ? 2160 : 3024)
        let duration: TimeInterval = isVideo
            ? (expectedDuration ?? recorded?.duration ?? 60)
            : 0
        let expected: PixelDimensions?
        if isVideo {
            expected = VideoDownscale.displayTarget(
                width: width, height: height, enabled: downscales4KTo1080p
            )
        } else if kind == .photo {
            expected = PhotoDownscale.displayTarget(
                width: width, height: height, enabled: photoDownscalesTo12MP
            )
        } else {
            expected = nil
        }
        let originalFacts = MediaFacts(
            duration: isVideo ? (recorded?.duration ?? 60) : 0,
            pixelWidth: width, pixelHeight: height,
            byteSize: source, hasAudio: false
        )
        let copyFacts = MediaFacts(
            duration: duration,
            pixelWidth: expected?.width ?? width,
            pixelHeight: expected?.height ?? height,
            byteSize: copyBytes, hasAudio: false
        )
        let failures = VerificationRules.failures(
            kind: kind, original: originalFacts, copy: copyFacts,
            expectedDimensions: expected, expectedDuration: expectedDuration
        )
        return VerificationReport(failures: failures, original: originalFacts, copy: copyFacts)
    }

    func verifyLivePhoto(
        original: ExportedOriginal, copyURL: URL,
        motionCopyURL: URL?, plan: LivePhotoPlan
    ) async -> VerificationReport {
        await MediaVerifier().verifyLivePhoto(
            original: original, copyURL: copyURL,
            motionCopyURL: motionCopyURL, plan: plan
        )
    }
}

private enum DemoAssetFacts {
    private static let lock = NSLock()
    private static var entries: [String: (width: Int, height: Int, duration: TimeInterval)] = [:]

    static func record(url: URL, asset: AssetSnapshot) {
        lock.lock()
        entries[url.path] = (asset.pixelWidth, asset.pixelHeight, asset.duration)
        lock.unlock()
    }

    static func facts(for url: URL) -> (width: Int, height: Int, duration: TimeInterval)? {
        lock.lock()
        defer { lock.unlock() }
        return entries[url.path]
    }
}

private enum DemoMediaError: Error {
    case failed
}

private enum DemoMedia {
    static func imageSize(at url: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        if orientation >= 5 && orientation <= 8 { return (height, width) }
        return (width, height)
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func writePhoto(to url: URL) throws {
        let width = 1200
        let height = 800
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DemoMediaError.failed }
        for row in stride(from: 0, to: height, by: 40) {
            for column in stride(from: 0, to: width, by: 40) {
                let red = Double(column) / Double(width) * 0.85 + 0.1
                let green = Double(row) / Double(height) * 0.85 + 0.1
                let blue = Double((row + column) % 320) / 320.0 * 0.8 + 0.1
                context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
                context.fill(CGRect(x: column, y: row, width: 40, height: 40))
            }
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
              ) else { throw DemoMediaError.failed }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw DemoMediaError.failed }
    }

    static func writeVideo(to url: URL) async throws {
        let width = 640
        let height = 360
        let fps: Int32 = 30
        let duration = 1.5
        let bitrate = 4_000_000
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: bufferAttributes
        )
        writer.add(input)
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, bufferAttributes as CFDictionary, &pool)
        guard let pool else { throw DemoMediaError.failed }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let frameCount = max(1, Int(duration * Double(fps)))
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            guard let buffer = pixelBuffer else { throw DemoMediaError.failed }
            fill(buffer, frame: frame)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                throw DemoMediaError.failed
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw DemoMediaError.failed }
    }

    private static func fill(_ buffer: CVPixelBuffer, frame: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let width = CVPixelBufferGetWidth(buffer)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            let rowPointer = pointer + row * bytesPerRow
            for column in 0..<width {
                let offset = column * 4
                rowPointer[offset] = UInt8((column + frame * 4) % 256)
                rowPointer[offset + 1] = UInt8((row + frame * 2) % 256)
                rowPointer[offset + 2] = UInt8((column + row + frame * 6) % 256)
                rowPointer[offset + 3] = 255
            }
        }
    }
}

private struct DemoMetadataProvider: ItemMetadataProviding {
    let store: DemoStore
    func metadata(for asset: AssetSnapshot) async throws -> ItemMetadata {
        store.metadata(for: asset)
    }
}

private final class DemoPhotosService: PhotosReplacing, @unchecked Sendable {
    private let store: DemoStore

    init(store: DemoStore) {
        self.store = store
    }

    func createCopy(_ context: ReplacementContext) async throws -> String {
        // A short pause so the commit progress screen is visible in demo runs.
        try? await Task.sleep(nanoseconds: 120_000_000)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: context.copyURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let dims = DemoMedia.imageSize(at: context.copyURL) ?? (context.original.pixelWidth, context.original.pixelHeight)
        return store.createCopy(
            context: context, byteSize: max(1, bytes),
            typeIdentifier: context.copyTypeIdentifier,
            pixelWidth: dims.0, pixelHeight: dims.1
        )
    }

    func verifyOutputKind(identifier: String, kind: MediaKind) async -> Bool {
        guard let asset = store.asset(for: identifier) else { return false }
        switch kind {
        case .livePhoto: return asset.isLivePhoto && !asset.isVideo
        case .photo: return !asset.isLivePhoto && !asset.isVideo
        case .video: return asset.isVideo
        }
    }

    func verifyCopy(identifier: String, matches metadata: ItemMetadata) async throws -> [MetadataIssue] {
        guard let stored = store.storedMetadata(for: identifier) else { return [.copyMissing] }
        return MetadataVerification.failures(expected: metadata, actual: stored)
    }

    func confirmCopyStored(originalIdentifier: String, copyIdentifier: String) async -> CloudConfirmation {
        .notNeeded
    }

    func originalLiveState(identifier: String) async -> LiveOriginalState? {
        store.liveState(for: identifier)
    }

    func deleteOriginals(_ identifiers: [String]) async throws -> DeletionOutcome {
        store.delete(identifiers: identifiers)
    }

    func discardCopy(identifier: String) async {
        store.discard(identifier: identifier)
    }
}

extension DemoPhotosService: LibraryUndoing {
    func undo(_ entry: HistoryEntry) async -> UndoOutcome {
        store.undo(entry: entry)
    }
}
