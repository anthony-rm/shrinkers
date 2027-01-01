import Foundation

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case hevc
    case h264
}

/// How the comparison shows the original and the compressed copy.
public enum ComparisonStyle: String, Codable, CaseIterable, Sendable {
    /// One canvas with a draggable centre bar: left of the bar is the
    /// original, right of it the compressed copy.
    case wipe
    /// Two equal panes: original left, compressed copy right.
    case sideBySide
}

/// Power-user overrides applied on top of the selected preset. Average users
/// never need to see these; leaving a field nil keeps the preset's value.
public struct EncodingOverrides: Codable, Equatable, Sendable {
    public var videoBitsPerPixelPerFrame: Double?
    public var photoQuality: Double?
    public var keyFrameIntervalSeconds: Double?
    public var audioBitrate: Int?
    public var videoCodec: VideoCodec
    /// Explicit opt-in for Smallest files: videos 4K and larger become 1080p.
    public var downscale4KTo1080p: Bool
    /// Explicit opt-in for Smallest files: photos above 12 MP become ~12 MP.
    public var downscalePhotosTo12MP: Bool

    public init(
        videoBitsPerPixelPerFrame: Double? = nil,
        photoQuality: Double? = nil,
        keyFrameIntervalSeconds: Double? = nil,
        audioBitrate: Int? = nil,
        videoCodec: VideoCodec = .hevc,
        downscale4KTo1080p: Bool = false,
        downscalePhotosTo12MP: Bool = false
    ) {
        self.videoBitsPerPixelPerFrame = videoBitsPerPixelPerFrame
        self.photoQuality = photoQuality
        self.keyFrameIntervalSeconds = keyFrameIntervalSeconds
        self.audioBitrate = audioBitrate
        self.videoCodec = videoCodec
        self.downscale4KTo1080p = downscale4KTo1080p
        self.downscalePhotosTo12MP = downscalePhotosTo12MP
    }

    public static let none = EncodingOverrides()

    public var isDefault: Bool {
        videoBitsPerPixelPerFrame == nil
            && photoQuality == nil
            && keyFrameIntervalSeconds == nil
            && audioBitrate == nil
            && videoCodec == .hevc
            && !downscale4KTo1080p
            && !downscalePhotosTo12MP
    }

    /// Only Smallest files honors the downscale opt-in; the other presets
    /// keep original dimensions even when the box is ticked.
    public func resolvedDownscale4KTo1080p(for preset: Preset) -> Bool {
        preset == .max && downscale4KTo1080p
    }

    public func resolvedDownscalePhotos(for preset: Preset) -> Bool {
        preset == .max && downscalePhotosTo12MP
    }

    public func resolvedVideoBitsPerPixel(for preset: Preset) -> Double {
        let raw = videoBitsPerPixelPerFrame ?? SavingsEstimator.videoBitsPerPixelPerFrame[preset] ?? 0.028
        return min(0.12, max(0.004, raw))
    }

    public func resolvedPhotoQuality(for preset: Preset) -> Double {
        guard let quality = photoQuality else { return EncodingTargets.photoQuality(preset: preset) }
        return min(1.0, max(0.1, quality))
    }

    public func resolvedPhotoBitsPerPixel(for preset: Preset) -> Double {
        let base = SavingsEstimator.photoBitsPerPixel[preset] ?? 0.9
        let defaultQuality = EncodingTargets.photoQuality(preset: preset)
        guard let quality = photoQuality, defaultQuality > 0 else { return base }
        return base * min(1.0, max(0.1, quality)) / defaultQuality
    }

    public func resolvedKeyFrameIntervalSeconds() -> Double {
        min(10, max(0.5, keyFrameIntervalSeconds ?? 2))
    }

    public func resolvedAudioBitrate() -> Int {
        let raw = audioBitrate ?? Int(EncodingTargets.audioBitrate)
        return min(320_000, max(64_000, raw))
    }

    private enum CodingKeys: String, CodingKey {
        case videoBitsPerPixelPerFrame, photoQuality, keyFrameIntervalSeconds, audioBitrate, videoCodec
        case downscale4KTo1080p, downscalePhotosTo12MP
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        videoBitsPerPixelPerFrame = try container.decodeIfPresent(Double.self, forKey: .videoBitsPerPixelPerFrame)
        photoQuality = try container.decodeIfPresent(Double.self, forKey: .photoQuality)
        keyFrameIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .keyFrameIntervalSeconds)
        audioBitrate = try container.decodeIfPresent(Int.self, forKey: .audioBitrate)
        videoCodec = try container.decodeIfPresent(VideoCodec.self, forKey: .videoCodec) ?? .hevc
        downscale4KTo1080p = try container.decodeIfPresent(Bool.self, forKey: .downscale4KTo1080p) ?? false
        downscalePhotosTo12MP = try container.decodeIfPresent(Bool.self, forKey: .downscalePhotosTo12MP) ?? false
    }
}

public struct CompressionSettings: Codable, Equatable, Sendable {
    public var overrides: EncodingOverrides
    public var photoFormat: PhotoOutputFormat
    /// How the stage shows original vs compressed: wipe with a movable bar
    /// (default) or both side by side.
    public var comparisonStyle: ComparisonStyle
    /// Opt-in fast mode: background queue, Compress all, and one Replace pass
    /// over every compressed copy. Off by default.
    public var fastMode: Bool

    public init(
        overrides: EncodingOverrides = .none,
        photoFormat: PhotoOutputFormat = .matchOriginal,
        comparisonStyle: ComparisonStyle = .wipe,
        fastMode: Bool = false
    ) {
        self.overrides = overrides
        self.photoFormat = photoFormat
        self.comparisonStyle = comparisonStyle
        self.fastMode = fastMode
    }

    private enum CodingKeys: String, CodingKey {
        case overrides, photoFormat, comparisonStyle, fastMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        overrides = try container.decodeIfPresent(EncodingOverrides.self, forKey: .overrides) ?? .none
        photoFormat = try container.decodeIfPresent(PhotoOutputFormat.self, forKey: .photoFormat) ?? .matchOriginal
        comparisonStyle = try container.decodeIfPresent(ComparisonStyle.self, forKey: .comparisonStyle) ?? .wipe
        fastMode = try container.decodeIfPresent(Bool.self, forKey: .fastMode) ?? false
    }
}

/// Persists the power-user settings. Missing or corrupt data falls back to the
/// defaults (presets only, preview before replacement).
public final class CompressionSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "shrinkers.compressionSettings") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> CompressionSettings {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key), !data.isEmpty,
              let settings = try? JSONDecoder().decode(CompressionSettings.self, from: data) else {
            return CompressionSettings()
        }
        return settings
    }

    public func save(_ settings: CompressionSettings) {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }
}
