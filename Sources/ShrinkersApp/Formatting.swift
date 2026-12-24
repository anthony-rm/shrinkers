import Foundation
import ShrinkersCore

enum PresetCopy {
    /// Concrete effect of the selected tier for both media kinds. Uses 4K/30
    /// as the reference for video so the number is comparable between tiers;
    /// actual bitrate scales with pixel count and frame rate.
    static func detail(preset: Preset, overrides: EncodingOverrides) -> String {
        let downscales = overrides.resolvedDownscale4KTo1080p(for: preset)
        let photoDownscales = overrides.resolvedDownscalePhotos(for: preset)
        let bitrateWidth = downscales ? VideoDownscale.landscapeTarget.width : 3840
        let bitrateHeight = downscales ? VideoDownscale.landscapeTarget.height : 2160
        let bitrate = EncodingTargets.videoBitrate(
            preset: preset, pixelWidth: bitrateWidth, pixelHeight: bitrateHeight,
            framesPerSecond: 30, overrides: overrides
        )
        let mbps = (Double(bitrate) / 1_000_000).formatted(.number.precision(.fractionLength(1)))
        let quality = Int((EncodingTargets.photoQuality(preset: preset, overrides: overrides) * 100).rounded())
        let codec = overrides.videoCodec == .hevc ? "HEVC" : "H.264"
        if downscales {
            if photoDownscales {
                return localized(
                    "4K → 1080p · %@ ~%@ Mbps at 1080p · photos 12 MP, %d%% quality",
                    codec, mbps, quality
                )
            }
            return localized(
                "4K → 1080p · %@ ~%@ Mbps at 1080p · photos %d%% quality",
                codec, mbps, quality
            )
        }
        if photoDownscales {
            return localized(
                "Original resolution · %@ ~%@ Mbps at 4K/30 · photos 12 MP, %d%% quality",
                codec, mbps, quality
            )
        }
        return localized(
            "Original resolution · %@ ~%@ Mbps at 4K/30 · photos %d%% quality",
            codec, mbps, quality
        )
    }
}

enum CommitCopy {
    static func notice(_ summary: CommitSummary) -> String {
        let freed = DisplayFormat.bytes(summary.freedBytes)
        return summary.replacedCount == 1
            ? localized("Replaced 1 original · freed %@", freed)
            : localized("Replaced %d originals · freed %@", summary.replacedCount, freed)
    }
}

enum DeletionCopy {
    static func title(for items: [AssetSnapshot], isFolder: Bool) -> String {
        let count = items.count
        if isFolder {
            return count == 1
                ? localized("Move 1 item to the Trash?")
                : localized("Move %d items to the Trash?", count)
        }
        return count == 1
            ? localized("Move 1 item to Recently Deleted?")
            : localized("Move %d items to Recently Deleted?", count)
    }

    static func message(for items: [AssetSnapshot], isFolder: Bool, totalBytes: Int64) -> String {
        let size = DisplayFormat.bytes(max(0, totalBytes))
        if isFolder {
            return items.count == 1
                ? localized("This frees %@. You can recover it from the Trash.", size)
                : localized("This frees %@. You can recover them from the Trash.", size)
        }
        return items.count == 1
            ? localized("This frees %@. You can recover it from Recently Deleted in Photos for 30 days.", size)
            : localized("This frees %@. You can recover them from Recently Deleted in Photos for 30 days.", size)
    }

    static func confirmButton(isFolder: Bool) -> String {
        isFolder ? localized("Move to Trash") : localized("Move to Recently Deleted")
    }
}

enum DisplayFormat {
    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.isAdaptive = true
        formatter.zeroPadsFractionDigits = false
        return formatter
    }()

    static func bytes(_ value: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, value))
    }

    static func estimated(_ value: Int64) -> String {
        localized("~ %@", bytes(value))
    }

    static func threshold(_ value: Int64) -> String {
        localized("%d MB", Int(value / SelectionRules.megabyte))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "" }
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func videoResolution(width: Int, height: Int) -> String {
        let longSide = max(width, height)
        if longSide >= 3840 { return "4K" }
        if longSide >= 1920 { return "1080p" }
        if width > 0, height > 0 { return "\(width) × \(height)" }
        return ""
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func dateTime(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func mediaTitle(for asset: AssetSnapshot) -> String {
        switch asset.kind {
        case .video:
            let parts = [
                localized("Video"),
                videoResolution(width: asset.pixelWidth, height: asset.pixelHeight),
                duration(asset.duration),
            ]
            return parts.filter { !$0.isEmpty }.joined(separator: " · ")
        case .photo:
            return localized("Photo · %d × %d", asset.pixelWidth, asset.pixelHeight)
        case .livePhoto:
            return localized("Live Photo · %d × %d", asset.pixelWidth, asset.pixelHeight)
        }
    }

    static func mediaTitle(kind: String, pixelWidth: Int, pixelHeight: Int, duration: TimeInterval) -> String {
        switch kind {
        case MediaKind.video.rawValue:
            let parts = [localized("Video"), videoResolution(width: pixelWidth, height: pixelHeight), self.duration(duration)]
            return parts.filter { !$0.isEmpty }.joined(separator: " · ")
        case MediaKind.livePhoto.rawValue:
            return localized("Live Photo · %d × %d", pixelWidth, pixelHeight)
        default:
            return localized("Photo · %d × %d", pixelWidth, pixelHeight)
        }
    }

    /// Why an item can't be compressed with the current preset, or nil when
    /// it can.
    static func skippedReason(for asset: AssetSnapshot, preset: Preset, overrides: EncodingOverrides = .none) -> String? {
        if asset.kind == .livePhoto {
            return asset.hasAdjustments ? localized("Edited Live Photos are skipped.") : nil
        }
        if asset.knownByteSize == nil { return localized("Photos didn't report a size.") }
        guard SavingsEstimator.projectedByteSize(for: asset, preset: preset, overrides: overrides) != nil else {
            return localized("Size can't be estimated.")
        }
        if !SavingsEstimator.isEstimatedToShrink(asset, preset: preset, overrides: overrides) {
            return localized("No smaller copy is expected.")
        }
        return nil
    }

    static func projectedLine(for asset: AssetSnapshot, preset: Preset, overrides: EncodingOverrides = .none) -> String {
        guard let size = asset.knownByteSize else { return localized("Not estimated") }
        if asset.kind == .livePhoto {
            return asset.hasAdjustments ? localized("Skipped") : localized("Convert or compress")
        }
        guard let saving = SavingsEstimator.estimatedSavings(for: asset, preset: preset, overrides: overrides) else {
            return localized("No estimate")
        }
        guard saving > 0 else { return localized("No gain") }
        return "→ " + estimated(size - saving)
    }

    /// Human ETA for the scanning screen: "about 12 seconds", "about 1 min 20 s".
    static func remaining(_ seconds: TimeInterval) -> String {
        let rounded = Int(max(0, seconds).rounded(.up))
        if rounded <= 1 { return localized("less than a second") }
        if rounded < 60 { return localized("about %d seconds", rounded) }
        let totalMinutes = rounded / 60
        let secs = rounded % 60
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes == 0
                ? localized("about %d h", hours)
                : localized("about %d h %d min", hours, minutes)
        }
        if secs == 0 { return localized("about %d min", totalMinutes) }
        if totalMinutes >= 10 { return localized("about %d min", totalMinutes) }
        return localized("about %d min %d s", totalMinutes, secs)
    }

    static func savedFraction(source: Int64, result: Int64) -> Int? {
        guard source > 0, result >= 0, result < source else { return nil }
        let fraction = Double(source - result) / Double(source)
        return Int((fraction * 100).rounded())
    }
}
