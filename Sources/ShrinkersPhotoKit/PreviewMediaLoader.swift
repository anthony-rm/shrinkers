import AppKit
import AVFoundation
import Photos

/// On-demand preview images and playable video assets for the main window.
///
/// Read-only: nothing is written to the library. PhotoKit may fetch
/// iCloud-optimized bytes while the user is looking at an item; thumbnails and
/// stage images are cached so scrolling and re-focusing stay instant.
public final class PhotoKitPreviewLoader: @unchecked Sendable {
    public static let shared = PhotoKitPreviewLoader()

    private let manager = PHImageManager.default()
    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 160 * 1024 * 1024
        return cache
    }()

    private init() {}

    /// Square-ish center crop for list thumbnails.
    public func thumbnail(for identifier: String, pixelSize: CGFloat) async -> NSImage? {
        await loadImage(
            identifier: identifier, pixelSize: pixelSize,
            contentMode: .aspectFill, resizeMode: .fast, kind: "thumb"
        )
    }

    /// Fit-inside image for the main preview stage.
    public func previewImage(for identifier: String, maxPixelSize: CGFloat) async -> NSImage? {
        await loadImage(
            identifier: identifier, pixelSize: maxPixelSize,
            contentMode: .aspectFit, resizeMode: .exact, kind: "stage"
        )
    }

    /// The paired motion clip of an unedited Live Photo, written to a cache
    /// file so the picker can scrub it. Read-only; only called on explicit
    /// focus and never during a scan.
    public func liveMotionURL(for identifier: String) async -> URL? {
        guard let asset = fetchAsset(identifier), !asset.hasAdjustments else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let motion = resources.first(where: { $0.type == .pairedVideo })
            ?? resources.first(where: { $0.type == .fullSizePairedVideo }) else { return nil }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShrinkersLivePreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = identifier.replacingOccurrences(of: "/", with: "_")
        let destination = directory.appendingPathComponent("\(safeName).mov")
        if FileManager.default.fileExists(atPath: destination.path) {
            return destination
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().writeData(
                for: motion, toFile: destination, options: options
            ) { error in
                if error == nil, FileManager.default.fileExists(atPath: destination.path) {
                    continuation.resume(returning: destination)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// The current version of a video as an AVAsset (local or iCloud-backed).
    public func videoAsset(for identifier: String) async -> AVAsset? {
        guard let asset = fetchAsset(identifier) else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            manager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let avAsset {
                    once.resume(avAsset)
                } else if let info,
                          info[PHImageErrorKey] != nil
                            || (info[PHImageCancelledKey] as? Bool) == true {
                    once.resume(nil)
                }
            }
        }
    }

    private func loadImage(
        identifier: String,
        pixelSize: CGFloat,
        contentMode: PHImageContentMode,
        resizeMode: PHImageRequestOptionsResizeMode,
        kind: String
    ) async -> NSImage? {
        let key = "\(kind)|\(identifier)|\(Int(pixelSize.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let asset = fetchAsset(identifier) else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = resizeMode
        options.version = .current
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let size = CGSize(width: pixelSize, height: pixelSize)
            manager.requestImage(
                for: asset, targetSize: size, contentMode: contentMode, options: options
            ) { [weak self] image, info in
                if let image {
                    if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    self?.store(image, forKey: key)
                    once.resume(image)
                } else if let info,
                          info[PHImageErrorKey] != nil
                            || (info[PHImageCancelledKey] as? Bool) == true {
                    once.resume(nil)
                }
            }
        }
    }

    private func store(_ image: NSImage, forKey key: NSString) {
        let pixels = max(1, image.size.width) * max(1, image.size.height)
        let cost = Int(min(pixels * 4, 64 * 1024 * 1024))
        cache.setObject(image, forKey: key, cost: cost)
    }

    private func fetchAsset(_ identifier: String) -> PHAsset? {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: options)
        return fetch.firstObject
    }
}

private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
