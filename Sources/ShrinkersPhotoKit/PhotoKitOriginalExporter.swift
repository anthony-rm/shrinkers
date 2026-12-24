import AVFoundation
import Foundation
import Photos
import ShrinkersCore
import UniformTypeIdentifiers

/// Exports the current version of a Photos item into a staging file so the
/// converter can read it. Read-only: nothing in the library changes. Edited
/// photos come out as Photos renders them; edited videos are exported as
/// their current composition. iCloud-only originals are downloaded by Photos
/// on explicit user command (never during a scan).
public final class PhotoKitOriginalExporter: OriginalExporting, ExportProgressReporting, @unchecked Sendable {
    private let lock = NSLock()
    private var progressHandler: (@Sendable (Double) -> Void)?

    public init() {}

    public func setProgressHandler(_ handler: (@Sendable (Double) -> Void)?) {
        lock.lock()
        progressHandler = handler
        lock.unlock()
    }

    private func report(_ fraction: Double) {
        lock.lock()
        let handler = progressHandler
        lock.unlock()
        handler?(min(max(fraction, 0), 1))
    }

    public func exportOriginal(for asset: AssetSnapshot, into directory: URL) async throws -> ExportedOriginal {
        guard let phAsset = Self.fetchAsset(asset.localIdentifier) else {
            throw ReplacementError.exportFailed(localized("The original is no longer in Photos."))
        }
        switch asset.kind {
        case .livePhoto:
            return try await exportLivePhoto(phAsset, asset: asset, into: directory)
        case .photo:
            return try await exportPhoto(phAsset, fallbackUTI: asset.uniformTypeIdentifier, into: directory)
        case .video:
            return try await exportVideo(phAsset, into: directory)
        }
    }

    private func exportLivePhoto(
        _ asset: PHAsset,
        asset snapshot: AssetSnapshot,
        into directory: URL
    ) async throws -> ExportedOriginal {
        guard !snapshot.hasAdjustments, !asset.hasAdjustments else {
            throw ReplacementError.exportFailed(localized("Edited Live Photos are skipped."))
        }
        let still = try await exportPhoto(
            asset, fallbackUTI: snapshot.uniformTypeIdentifier, into: directory
        )
        let resources = PHAssetResource.assetResources(for: asset)
        guard let motion = resources.first(where: { $0.type == .pairedVideo })
            ?? resources.first(where: { $0.type == .fullSizePairedVideo }) else {
            throw ReplacementError.exportFailed(localized("The Live Photo's motion clip isn't available."))
        }
        let typeIdentifier = motion.uniformTypeIdentifier
        let fileExtension = UTType(typeIdentifier)?.preferredFilenameExtension ?? "mov"
        let motionURL = directory.appendingPathComponent("original-motion.\(fileExtension)")
        try? FileManager.default.removeItem(at: motionURL)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { [weak self] progress in self?.report(progress) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(
                for: motion, toFile: motionURL, options: options
            ) { error in
                if let error {
                    continuation.resume(throwing: ReplacementError.exportFailed(
                        localized("The motion clip couldn't be staged: %@", error.localizedDescription)
                    ))
                } else {
                    continuation.resume()
                }
            }
        }
        let motionSize = (try? FileManager.default.attributesOfItem(
            atPath: motionURL.path
        )[.size] as? NSNumber)?.int64Value ?? 0
        return ExportedOriginal(
            url: still.url, kind: .livePhoto,
            uniformTypeIdentifier: still.uniformTypeIdentifier,
            byteSize: still.byteSize + motionSize,
            pairedVideoURL: motionURL,
            pairedVideoTypeIdentifier: typeIdentifier,
            pairedVideoByteSize: motionSize
        )
    }

    private func exportPhoto(_ asset: PHAsset, fallbackUTI: String?, into directory: URL) async throws -> ExportedOriginal {
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .none
        options.isNetworkAccessAllowed = true
        options.progressHandler = { [weak self] progress, _, _, _ in self?.report(progress) }

        let result: (data: Data, uti: String?) = try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, info in
                if let cancelled = info?[PHImageCancelledKey] as? Bool, cancelled {
                    continuation.resume(throwing: ReplacementError.exportFailed(localized("Reading the original was cancelled.")))
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: ReplacementError.exportFailed(error.localizedDescription))
                    return
                }
                guard let data, !data.isEmpty else {
                    continuation.resume(throwing: ReplacementError.exportFailed(localized("Photos didn't return the photo's data.")))
                    return
                }
                continuation.resume(returning: (data, uti))
            }
        }

        let typeIdentifier = result.uti ?? fallbackUTI
        let fileExtension = typeIdentifier
            .flatMap { UTType($0)?.preferredFilenameExtension } ?? "img"
        let url = directory.appendingPathComponent("original.\(fileExtension)")
        do {
            try result.data.write(to: url, options: .atomic)
        } catch {
            throw ReplacementError.exportFailed(localized("The photo couldn't be staged: %@", error.localizedDescription))
        }
        return ExportedOriginal(
            url: url, kind: .photo, uniformTypeIdentifier: typeIdentifier,
            byteSize: Int64(result.data.count)
        )
    }

    private func exportVideo(_ asset: PHAsset, into directory: URL) async throws -> ExportedOriginal {
        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { [weak self] progress, _, _, _ in self?.report(progress) }

        let videoAsset: AVAsset = try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let cancelled = info?[PHImageCancelledKey] as? Bool, cancelled {
                    continuation.resume(throwing: ReplacementError.exportFailed(localized("Reading the original was cancelled.")))
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: ReplacementError.exportFailed(error.localizedDescription))
                    return
                }
                guard let avAsset else {
                    continuation.resume(throwing: ReplacementError.exportFailed(localized("Photos didn't return the video.")))
                    return
                }
                continuation.resume(returning: avAsset)
            }
        }

        let sourceURL: URL? = (videoAsset as? AVURLAsset)?.url
        if let sourceURL, FileManager.default.fileExists(atPath: sourceURL.path) {
            let ext = sourceURL.pathExtension.isEmpty ? "mov" : sourceURL.pathExtension
            let destination = directory.appendingPathComponent("original.\(ext)")
            do {
                try FileManager.default.copyItem(at: sourceURL, to: destination)
            } catch {
                throw ReplacementError.exportFailed(localized("The video couldn't be staged: %@", error.localizedDescription))
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            let uti = UTType(filenameExtension: ext)?.identifier ?? "com.apple.quicktime-movie"
            return ExportedOriginal(url: destination, kind: .video, uniformTypeIdentifier: uti, byteSize: size)
        }

        // Edited or streaming originals arrive as a composition; render the
        // current version to a staging file first.
        let destination = directory.appendingPathComponent("original.mov")
        try await Self.exportComposition(videoAsset, to: destination)
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        return ExportedOriginal(
            url: destination, kind: .video,
            uniformTypeIdentifier: "com.apple.quicktime-movie", byteSize: size
        )
    }

    private static func exportComposition(_ asset: AVAsset, to url: URL) async throws {
        var lastError: Error?
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            try? FileManager.default.removeItem(at: url)
            session.outputURL = url
            session.outputFileType = .mov
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
            if session.status == .completed { return }
            lastError = session.error
        }
        throw ReplacementError.exportFailed(
            lastError?.localizedDescription ?? localized("The video couldn't be exported from Photos.")
        )
    }

    private static func fetchAsset(_ identifier: String) -> PHAsset? {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        return PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: options).firstObject
    }
}
