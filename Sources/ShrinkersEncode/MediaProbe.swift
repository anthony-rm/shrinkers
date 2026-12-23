import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ShrinkersCore

public enum MediaProbeError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case decodeFailed(String)
    case incomplete

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): return reason
        case .decodeFailed(let reason): return reason
        case .incomplete: return localized("The file is incomplete.")
        }
    }
}

/// Measures a media file: the facts verification needs, and full-decode
/// checks that prove a copy is readable end to end.
public enum MediaProbe {

    // MARK: - Video

    public static func videoFacts(at url: URL, byteSize: Int64? = nil) async throws -> MediaFacts {
        let asset = AVURLAsset(url: url)
        return try await videoFacts(for: asset, fallbackByteSize: byteSize ?? Self.fileSize(at: url))
    }

    public static func videoFacts(for asset: AVAsset, fallbackByteSize: Int64? = nil) async throws -> MediaFacts {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = videoTracks.first else {
            throw MediaProbeError.unreadable(localized("No video track."))
        }
        let duration = try await asset.load(.duration)
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let width = Int(abs(displayRect.width).rounded())
        let height = Int(abs(displayRect.height).rounded())

        return MediaFacts(
            duration: duration.isNumeric ? max(0, duration.seconds) : 0,
            pixelWidth: width,
            pixelHeight: height,
            byteSize: fallbackByteSize ?? 0,
            hasAudio: !audioTracks.isEmpty
        )
    }

    /// Decode every video sample of `url`. Throws on any reader error or when
    /// there are no decodable frames.
    @discardableResult
    public static func decodeVideoFully(at url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw MediaProbeError.unreadable(localized("No video track.")) }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MediaProbeError.unreadable(localized("The video couldn't be opened: %@", error.localizedDescription))
        }
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        )
        guard reader.canAdd(output) else {
            throw MediaProbeError.decodeFailed(localized("The video track can't be decoded."))
        }
        reader.add(output)
        guard reader.startReading() else {
            throw MediaProbeError.decodeFailed(reader.error?.localizedDescription ?? localized("The video couldn't be decoded."))
        }
        var frameCount = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil {
                frameCount += 1
            }
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
        }
        if reader.status != .completed {
            throw MediaProbeError.decodeFailed(reader.error?.localizedDescription ?? localized("The video stopped decoding partway."))
        }
        guard frameCount > 0 else {
            throw MediaProbeError.decodeFailed(localized("The video has no decodable frames."))
        }
        return frameCount
    }

    // MARK: - Photo

    public static func photoFacts(at url: URL, byteSize: Int64? = nil) throws -> MediaFacts {
        let source = try openImageSource(at: url)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        if width == 0 || height == 0 {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw MediaProbeError.unreadable(localized("The photo couldn't be read."))
            }
            width = image.width
            height = image.height
        }
        return MediaFacts(
            duration: 0,
            pixelWidth: width,
            pixelHeight: height,
            byteSize: byteSize ?? Self.fileSize(at: url),
            hasAudio: false
        )
    }

    /// Fully decode the first image, rejecting truncated or malformed files.
    @discardableResult
    public static func decodePhotoFully(at url: URL) throws -> (width: Int, height: Int) {
        let source = try openImageSource(at: url)
        let data = try Data(contentsOf: url)
        let type = CGImageSourceGetType(source) as String?
        guard isStructurallyComplete(data, typeIdentifier: type) else {
            throw MediaProbeError.incomplete
        }
        let status = CGImageSourceGetStatusAtIndex(source, 0)
        guard status == .statusComplete else {
            throw MediaProbeError.incomplete
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw MediaProbeError.decodeFailed(localized("The photo couldn't be decoded."))
        }
        return (image.width, image.height)
    }

    /// ImageIO happily returns a partial image for some truncated files and
    /// reports `.statusComplete` for others. The container's own end marker
    /// is the proof of completeness: JPEG EOI, PNG IEND, or a coherent ISO
    /// BMFF box layout for HEIC/HEIF.
    public static func isStructurallyComplete(_ data: Data, typeIdentifier: String?) -> Bool {
        let type = (typeIdentifier ?? "").lowercased()
        if type == "public.jpeg" || type == "public.jpg" {
            if isCompleteJPEG(data) { return true }
            // Samsung motion-photo/panorama trailers can omit the EOI marker
            // before their SEFT index; the SEFT marker at EOF is the proof.
            return data.count >= 4 && data.suffix(4).elementsEqual([0x53, 0x45, 0x46, 0x54])
        }
        if type == "public.png" {
            let trailer: [UInt8] = [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
            return data.count >= 8 && data.suffix(8).elementsEqual(trailer)
        }
        if type == "public.heic" || type == "public.heif" || type == "public.avif" {
            return isValidISOBoxLayout(data)
        }
        return true
    }

    /// Walk the top-level JPEG segments to the EOI marker, ignoring anything
    /// appended after it (XMP, Samsung trailers). Skipping segment payloads
    /// keeps EXIF thumbnails' own EOI bytes from masquerading as the end.
    private static func isCompleteJPEG(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return false }
        var index = 2
        while index < count {
            guard bytes[index] == 0xFF else { return false }
            while index < count, bytes[index] == 0xFF { index += 1 }
            guard index < count else { return false }
            let marker = bytes[index]
            index += 1
            switch marker {
            case 0xD9:
                return true
            case 0xD8, 0x01, 0xD0...0xD7:
                continue
            default:
                guard index + 2 <= count else { return false }
                let length = Int(bytes[index]) << 8 | Int(bytes[index + 1])
                guard length >= 2 else { return false }
                if marker == 0xDA {
                    var scan = index + length
                    guard scan <= count else { return false }
                    while scan < count {
                        guard bytes[scan] == 0xFF else { scan += 1; continue }
                        guard scan + 1 < count else { return false }
                        let next = bytes[scan + 1]
                        if next == 0x00 || next == 0xFF {
                            scan += next == 0xFF ? 1 : 2
                        } else if (0xD0...0xD7).contains(next) {
                            scan += 2
                        } else {
                            break
                        }
                    }
                    guard scan < count else { return false }
                    index = scan
                } else {
                    index += length
                    guard index <= count else { return false }
                }
            }
        }
        return false
    }

    private static func isValidISOBoxLayout(_ data: Data) -> Bool {
        let count = data.count
        var offset = 0
        var boxes = 0
        func readUInt32(at position: Int) -> UInt32 {
            let start = data.index(data.startIndex, offsetBy: position)
            let end = data.index(start, offsetBy: 4)
            return data[start..<end].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        while offset + 8 <= count {
            let size = readUInt32(at: offset)
            let typeStart = data.index(data.startIndex, offsetBy: offset + 4)
            let typeEnd = data.index(typeStart, offsetBy: 4)
            let boxType = String(bytes: data[typeStart..<typeEnd], encoding: .ascii) ?? ""
            if size == 0 {
                return boxes > 0 && (offset >= 8)
            }
            var boxSize = Int(size)
            var header = 8
            if size == 1 {
                guard offset + 16 <= count else { return false }
                let high = UInt64(readUInt32(at: offset + 8))
                let low = UInt64(readUInt32(at: offset + 12))
                let huge = (high << 32) | low
                guard huge <= UInt64(count - offset) else { return false }
                boxSize = Int(huge)
                header = 16
            }
            guard boxSize >= header, offset + boxSize <= count else { return false }
            if boxes == 0, boxType != "ftyp" { return false }
            boxes += 1
            offset += boxSize
            if offset == count { return boxes > 0 }
        }
        while offset < count {
            if data[data.index(data.startIndex, offsetBy: offset)] != 0 { return false }
            offset += 1
        }
        return boxes > 0
    }

    private static func openImageSource(at url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw MediaProbeError.unreadable(localized("The photo couldn't be opened."))
        }
        let status = CGImageSourceGetStatus(source)
        guard status == .statusComplete else {
            throw MediaProbeError.incomplete
        }
        return source
    }

    private static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// Verification using real probes: the copy must exist, be smaller, decode
/// fully and match the original's duration, displayed dimensions (which
/// carries orientation/framing) and audio presence.
public struct MediaVerifier: CopyVerifying {
    public init() {}

    public func verify(original: ExportedOriginal, copyURL: URL, kind: MediaKind) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: false, photoDownscalesTo12MP: false
        )
    }

    public func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool
    ) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p, photoDownscalesTo12MP: false
        )
    }

    public func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool,
        photoDownscalesTo12MP: Bool
    ) async -> VerificationReport {
        await verify(
            original: original, copyURL: copyURL, kind: kind,
            downscales4KTo1080p: downscales4KTo1080p,
            photoDownscalesTo12MP: photoDownscalesTo12MP,
            expectedDuration: nil
        )
    }

    public func verify(
        original: ExportedOriginal,
        copyURL: URL,
        kind: MediaKind,
        downscales4KTo1080p: Bool,
        photoDownscalesTo12MP: Bool,
        expectedDuration: TimeInterval?
    ) async -> VerificationReport {
        guard FileManager.default.fileExists(atPath: copyURL.path) else {
            return VerificationReport(failures: [.copyMissing], original: nil, copy: nil)
        }
        do {
            switch kind {
            case .video:
                let originalFacts = try await MediaProbe.videoFacts(at: original.url, byteSize: original.byteSize)
                let copyFacts = try await MediaProbe.videoFacts(at: copyURL)
                let expected = VideoDownscale.displayTarget(
                    width: originalFacts.pixelWidth, height: originalFacts.pixelHeight,
                    enabled: downscales4KTo1080p
                )
                var failures = VerificationRules.failures(
                    kind: .video, original: originalFacts, copy: copyFacts,
                    expectedDimensions: expected, expectedDuration: expectedDuration
                )
                do {
                    try await MediaProbe.decodeVideoFully(at: copyURL)
                } catch {
                    failures.append(.unreadable(localized("The copy doesn't decode fully.")))
                }
                return VerificationReport(failures: failures, original: originalFacts, copy: copyFacts)
            case .photo:
                let originalFacts = try MediaProbe.photoFacts(at: original.url, byteSize: original.byteSize)
                let copyFacts = try MediaProbe.photoFacts(at: copyURL)
                let expected = PhotoDownscale.displayTarget(
                    width: originalFacts.pixelWidth, height: originalFacts.pixelHeight,
                    enabled: photoDownscalesTo12MP
                )
                var failures = VerificationRules.failures(
                    kind: .photo, original: originalFacts, copy: copyFacts,
                    expectedDimensions: expected
                )

                do {
                    try MediaProbe.decodePhotoFully(at: copyURL)
                } catch {
                    failures.append(.unreadable(localized("The copy doesn't decode fully.")))
                }
                return VerificationReport(failures: failures, original: originalFacts, copy: copyFacts)
            case .livePhoto:
                return VerificationReport(
                    failures: [.unreadable(localized("Live Photos are skipped."))],
                    original: nil,
                    copy: nil
                )
            }
        } catch {
            return VerificationReport(
                failures: [.unreadable(localized("The copy couldn't be read back: %@", error.localizedDescription))],
                original: nil,
                copy: nil
            )
        }
    }
}

public extension MediaVerifier {
    /// Verify a Live Photo copy against the original. A motion frame becomes
    /// the expected still only when explicitly requested; otherwise the still
    /// must match the original's dimensions. Keeping motion requires the
    /// paired clip to fully decode and match the original's duration/size/audio.
    func verifyLivePhoto(
        original: ExportedOriginal,
        copyURL: URL,
        motionCopyURL: URL?,
        plan: LivePhotoPlan
    ) async -> VerificationReport {
        guard FileManager.default.fileExists(atPath: copyURL.path) else {
            return VerificationReport(failures: [.copyMissing], original: nil, copy: nil)
        }
        do {
            let originalStill = try MediaProbe.photoFacts(at: original.url)
            let copyStill = try MediaProbe.photoFacts(at: copyURL)
            let originalTotal = original.byteSize > 0
                ? original.byteSize
                : originalStill.byteSize + (original.pairedVideoURL.map(Self.fileSize) ?? 0)
            var copyTotal = copyStill.byteSize
            var failures: [VerificationFailure] = []
            var expectedWidth = originalStill.pixelWidth
            var expectedHeight = originalStill.pixelHeight
            var originalMotion: MediaFacts?
            var copyMotion: MediaFacts?

            if let paired = original.pairedVideoURL {
                originalMotion = try await MediaProbe.videoFacts(at: paired)
            }
            if plan.stillFrameTime != nil {
                guard let originalMotion else {
                    failures.append(.unreadable(localized("This Live Photo's motion clip isn't available.")))
                    return VerificationReport(failures: failures, original: nil, copy: nil)
                }
                expectedWidth = originalMotion.pixelWidth
                expectedHeight = originalMotion.pixelHeight
            }

            if plan.action == .compressLivePhoto {
                guard let originalMotion else {
                    failures.append(.unreadable(localized("This Live Photo's motion clip isn't available.")))
                    return VerificationReport(failures: failures, original: nil, copy: nil)
                }
                guard let motionCopyURL, FileManager.default.fileExists(atPath: motionCopyURL.path) else {
                    failures.append(.copyMissing)
                    return VerificationReport(failures: failures, original: nil, copy: nil)
                }
                let motionCopy = try await MediaProbe.videoFacts(at: motionCopyURL)
                copyMotion = motionCopy
                copyTotal += motionCopy.byteSize
                let motionFailures = VerificationRules.failures(
                    kind: .video, original: originalMotion, copy: motionCopy
                )
                for failure in motionFailures {
                    switch failure {
                    case .emptyCopy, .notSmaller:
                        continue
                    default:
                        failures.append(failure)
                    }
                }
                do {
                    try await MediaProbe.decodeVideoFully(at: motionCopyURL)
                } catch {
                    failures.append(.unreadable(localized("The paired video doesn't decode fully.")))
                }
            }

            if copyTotal <= 0 {
                failures.append(.emptyCopy)
            } else if copyTotal >= originalTotal {
                failures.append(.notSmaller(originalBytes: originalTotal, copyBytes: copyTotal))
            }
            if copyStill.pixelWidth != expectedWidth || copyStill.pixelHeight != expectedHeight {
                failures.append(.dimensionMismatch(
                    originalWidth: expectedWidth, originalHeight: expectedHeight,
                    copyWidth: copyStill.pixelWidth, copyHeight: copyStill.pixelHeight
                ))
            }
            do {
                try MediaProbe.decodePhotoFully(at: copyURL)
            } catch {
                failures.append(.unreadable(localized("The copy doesn't decode fully.")))
            }

            let originalFacts = MediaFacts(
                duration: 0, pixelWidth: originalStill.pixelWidth,
                pixelHeight: originalStill.pixelHeight, byteSize: originalTotal
            )
            let copyFacts = MediaFacts(
                duration: 0, pixelWidth: copyStill.pixelWidth,
                pixelHeight: copyStill.pixelHeight, byteSize: copyTotal
            )
            _ = (originalMotion, copyMotion)
            return VerificationReport(
                failures: failures, original: originalFacts, copy: copyFacts
            )
        } catch {
            return VerificationReport(
                failures: [.unreadable(localized("The copy couldn't be read back: %@", error.localizedDescription))],
                original: nil, copy: nil
            )
        }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
