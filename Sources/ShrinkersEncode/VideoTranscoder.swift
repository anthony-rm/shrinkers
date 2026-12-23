import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import ShrinkersCore
import VideoToolbox

public enum VideoTranscodeError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case cancelled
    case encodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): return reason
        case .cancelled: return localized("Compression was stopped.")
        case .encodeFailed(let reason): return reason
        }
    }
}

/// Re-encode one video into HEVC at the preset's bitrate, keeping the
/// source's orientation/framing, duration and metadata. Resolution is kept
/// except for the explicit Smallest-files 4K→1080p option; already-AAC audio
/// is remuxed untouched unless an audio bitrate override asks for re-encoding.
/// A trim range re-encodes only that slice and starts the copy at zero.
public struct VideoTranscoder {
    public init() {}

    public func transcode(
        source: URL,
        preset: Preset,
        overrides: EncodingOverrides = .none,
        to outputURL: URL,
        trimRange: TrimRange? = nil,
        preserveTimedMetadata: Bool = false,
        stillImageTime: TimeInterval? = nil,
        dropsStillImageTransform: Bool = false
    ) async throws {
        let asset = AVURLAsset(url: source)
        let videoTracks: [AVAssetTrack]
        do {
            videoTracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw VideoTranscodeError.unreadable(localized("The video couldn't be opened."))
        }
        guard let videoTrack = videoTracks.first else {
            throw VideoTranscodeError.unreadable(localized("The original has no video track."))
        }

        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.seconds > 0 else {
            throw VideoTranscodeError.unreadable(localized("The original has no duration."))
        }
        let resolvedTrim: TrimRange?
        if let trimRange {
            guard let resolved = trimRange.resolved(forTotalDuration: duration.seconds) else {
                throw VideoTranscodeError.unreadable(
                    localized("Choose a trim range that keeps at least 0.5 seconds and removes something.")
                )
            }
            resolvedTrim = resolved
        } else {
            resolvedTrim = nil
        }
        let trimStartTime = CMTime(seconds: resolvedTrim?.start ?? 0, preferredTimescale: 600)
        let trimDurationTime = CMTime(
            seconds: resolvedTrim?.duration ?? duration.seconds, preferredTimescale: 600
        )
        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = try await videoTrack.load(.nominalFrameRate)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let audioTrack = audioTracks.first
        let metadata = try await asset.load(.metadata)

        let width = Int(naturalSize.width.rounded())
        let height = Int(naturalSize.height.rounded())
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0 else {
            throw VideoTranscodeError.unreadable(localized("The original's dimensions can't be encoded."))
        }

        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let displayedWidth = Int(abs(displayRect.width).rounded())
        let displayedHeight = Int(abs(displayRect.height).rounded())
        let outputSize = VideoDownscale.encodedDimensions(
            naturalWidth: width, naturalHeight: height,
            displayedWidth: displayedWidth, displayedHeight: displayedHeight,
            preset: preset, overrides: overrides
        )
        let outputWidth = outputSize.width
        let outputHeight = outputSize.height

        let fps = nominalFPS > 0 ? Double(nominalFPS) : SavingsEstimator.assumedFramesPerSecond
        let bitrate = EncodingTargets.videoBitrate(
            preset: preset, pixelWidth: outputWidth, pixelHeight: outputHeight,
            framesPerSecond: fps, overrides: overrides
        )
        let codec = overrides.videoCodec

        let formats = try await videoTrack.load(.formatDescriptions)
        let sourceFormat = formats.first
        let tenBit: Bool = {
            guard let sourceFormat else { return false }
            let subType = CMFormatDescriptionGetMediaSubType(sourceFormat)
            return subType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                || subType == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        }()
        let tenBitEncode = tenBit && codec == .hevc
        let pixelFormat = tenBitEncode
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

        let keyFrameInterval = max(1, Int((fps * overrides.resolvedKeyFrameIntervalSeconds()).rounded()))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
            AVVideoMaxKeyFrameIntervalKey: keyFrameInterval,
        ]
        switch codec {
        case .hevc:
            compression[AVVideoProfileLevelKey] = tenBitEncode
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String
                : kVTProfileLevel_HEVC_Main_AutoLevel as String
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }

        var videoSettings: [String: Any] = [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: outputWidth,
            AVVideoHeightKey: outputHeight,
            AVVideoCompressionPropertiesKey: compression,
        ]
        if outputWidth != width || outputHeight != height {
            videoSettings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspect
        }

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            try? FileManager.default.removeItem(at: outputURL)
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw VideoTranscodeError.encodeFailed(error.localizedDescription)
        }
        writer.metadata = metadata
        writer.shouldOptimizeForNetworkUse = false

        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        )
        videoOutput.alwaysCopiesSampleData = false
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = transform

        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
            throw VideoTranscodeError.encodeFailed(localized("The video can't be prepared for encoding."))
        }
        reader.add(videoOutput)
        writer.add(videoInput)

        var audioOutput: AVAssetReaderTrackOutput?
        var audioInput: AVAssetWriterInput?
        if let audioTrack {
            let formats = try await audioTrack.load(.formatDescriptions)
            if let pipe = Self.addAudioPipe(
                track: audioTrack, format: formats.first, overrides: overrides,
                reader: reader, writer: writer
            ) {
                audioOutput = pipe.output
                audioInput = pipe.input
            }
        }

        var metadataPipes: [MetadataPipe] = []
        if preserveTimedMetadata {
            let metadataTracks = try await asset.loadTracks(withMediaType: .metadata)
            for track in metadataTracks {
                let formats = try await track.load(.formatDescriptions)
                guard let format = formats.first else { continue }
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let input = AVAssetWriterInput(
                    mediaType: .metadata, outputSettings: nil, sourceFormatHint: format
                )
                input.expectsMediaDataInRealTime = false
                guard reader.canAdd(output), writer.canAdd(input) else {
                    throw VideoTranscodeError.encodeFailed(
                        localized("The Live Photo's metadata track couldn't be copied.")
                    )
                }
                reader.add(output)
                writer.add(input)
                metadataPipes.append(MetadataPipe(
                    output: output, input: input,
                    readerAdaptor: AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output),
                    writerAdaptor: AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
                ))
            }
        }

        guard writer.startWriting() else {
            throw VideoTranscodeError.encodeFailed(writer.error?.localizedDescription ?? localized("The encoder couldn't start."))
        }
        // The reader only yields samples inside the trim window; starting the
        // session at the window's start keeps them at time zero in the copy.
        if resolvedTrim != nil {
            reader.timeRange = CMTimeRange(start: trimStartTime, duration: trimDurationTime)
            writer.startSession(atSourceTime: trimStartTime)
        } else {
            writer.startSession(atSourceTime: .zero)
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw VideoTranscodeError.encodeFailed(reader.error?.localizedDescription ?? localized("The original couldn't be read."))
        }

        let queue = DispatchQueue(label: "com.shrinkers.video-transcode")
        let group = DispatchGroup()

        SamplePump(output: videoOutput, input: videoInput, group: group).start(on: queue)
        if let audioOutput, let audioInput {
            SamplePump(output: audioOutput, input: audioInput, group: group).start(on: queue)
        }
        for pipe in metadataPipes {
            group.enter()
            pipe.input.requestMediaDataWhenReady(on: queue) {
                while pipe.input.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        pipe.input.markAsFinished()
                        group.leave()
                        return
                    }
                    guard let timedGroup = pipe.readerAdaptor.nextTimedMetadataGroup() else {
                        pipe.input.markAsFinished()
                        group.leave()
                        return
                    }
                    let groupToAppend: AVTimedMetadataGroup = {
                        let hasStillMarker = timedGroup.items.contains(where: { Self.isStillImageTime($0) })
                        guard hasStillMarker,
                              stillImageTime != nil || dropsStillImageTransform
                        else { return timedGroup }
                        let items: [AVMetadataItem] = dropsStillImageTransform
                            ? timedGroup.items.filter { !Self.isStillImageTransform($0) }
                            : timedGroup.items
                        let mutable = AVMutableTimedMetadataGroup(
                            items: items, timeRange: timedGroup.timeRange
                        )
                        if let stillImageTime {
                            mutable.timeRange = CMTimeRange(
                                start: CMTime(seconds: max(0, stillImageTime), preferredTimescale: 600),
                                duration: timedGroup.timeRange.duration
                            )
                        }
                        return mutable
                    }()
                    if !pipe.writerAdaptor.append(groupToAppend) {
                        pipe.input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: queue) {
                continuation.resume()
            }
        }

        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoTranscodeError.cancelled
        }
        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoTranscodeError.encodeFailed(reader.error?.localizedDescription ?? localized("The original stopped reading."))
        }
        if writer.status == .writing {
            await writer.finishWriting()
        }
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoTranscodeError.encodeFailed(writer.error?.localizedDescription ?? localized("The encode didn't finish."))
        }
    }
}

// AVFoundation objects are non-Sendable but confined to the serial transcode
// queue: each pump is created and driven on `queue` and reports via `group`.
private final class SamplePump: @unchecked Sendable {
    private let output: AVAssetReaderOutput
    private let input: AVAssetWriterInput
    private let group: DispatchGroup

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput, group: DispatchGroup) {
        self.output = output
        self.input = input
        self.group = group
    }

    func start(on queue: DispatchQueue) {
        group.enter()
        input.requestMediaDataWhenReady(on: queue) { [self] in
            while input.isReadyForMoreMediaData {
                if Task.isCancelled {
                    input.markAsFinished()
                    group.leave()
                    return
                }
                if let buffer = output.copyNextSampleBuffer() {
                    if !input.append(buffer) {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                } else {
                    input.markAsFinished()
                    group.leave()
                    return
                }
            }
        }
    }
}

private struct MetadataPipe: @unchecked Sendable {
    let output: AVAssetReaderTrackOutput
    let input: AVAssetWriterInput
    let readerAdaptor: AVAssetReaderOutputMetadataAdaptor
    let writerAdaptor: AVAssetWriterInputMetadataAdaptor
}

private extension VideoTranscoder {
    struct AudioPipe {
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
    }

    struct AudioProfile {
        let sampleRate: Double
        let channels: Int
    }

    static let aacSubtypes: Set<FourCharCode> = [
        kAudioFormatMPEG4AAC,
        kAudioFormatMPEG4AAC_HE,
        kAudioFormatMPEG4AAC_HE_V2,
        kAudioFormatMPEG4AAC_LD,
        kAudioFormatMPEG4AAC_ELD,
        kAudioFormatMPEG4AAC_ELD_SBR,
        kAudioFormatMPEG4AAC_ELD_V2,
        kAudioFormatMPEG4AAC_Spatial,
    ]

    /// Already-AAC audio is remuxed untouched unless the user set an explicit
    /// audio bitrate override. Other audio is decoded and re-encoded to AAC
    /// at a rate the AAC encoder supports, preserving mono/stereo.
    static func addAudioPipe(
        track: AVAssetTrack,
        format: CMFormatDescription?,
        overrides: EncodingOverrides,
        reader: AVAssetReader,
        writer: AVAssetWriter
    ) -> AudioPipe? {
        if let format, overrides.audioBitrate == nil,
           aacSubtypes.contains(CMFormatDescriptionGetMediaSubType(format)) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(
                mediaType: .audio, outputSettings: nil, sourceFormatHint: format
            )
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(output), writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                return AudioPipe(output: output, input: input)
            }
        }

        let profile = audioProfile(format: format)
        var candidates = [profile]
        if profile.sampleRate != 48_000 || profile.channels != 2 {
            candidates.append(AudioProfile(sampleRate: 48_000, channels: 2))
        }
        if profile.sampleRate != 44_100 || profile.channels != 2 {
            candidates.append(AudioProfile(sampleRate: 44_100, channels: 2))
        }
        for candidate in candidates {
            if let pipe = addTranscodedAudioPipe(
                track: track, profile: candidate, overrides: overrides,
                reader: reader, writer: writer
            ) {
                return pipe
            }
        }
        return nil
    }

    static func audioProfile(format: CMFormatDescription?) -> AudioProfile {
        let asbd = format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sourceRate = asbd?.mSampleRate ?? 0
        let sourceChannels = Int(asbd?.mChannelsPerFrame ?? 0)
        let channels = sourceChannels == 1 ? 1 : 2
        return AudioProfile(sampleRate: encodableSampleRate(sourceRate: sourceRate), channels: channels)
    }

    /// Apple's AAC encoder rejects low sample rates and channel counts at
    /// append time rather than via `canApply`, and its bitrate ceiling shrinks
    /// with the rate. Resample anything outside 44.1/48 kHz to one of them.
    static func encodableSampleRate(sourceRate: Double) -> Double {
        if abs(sourceRate - 44_100) < 1 { return 44_100 }
        if abs(sourceRate - 48_000) < 1 { return 48_000 }
        return sourceRate > 48_000 ? 48_000 : 44_100
    }

    static func addTranscodedAudioPipe(
        track: AVAssetTrack,
        profile: AudioProfile,
        overrides: EncodingOverrides,
        reader: AVAssetReader,
        writer: AVAssetWriter
    ) -> AudioPipe? {
        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: profile.sampleRate,
            AVNumberOfChannelsKey: profile.channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: profile.sampleRate,
            AVNumberOfChannelsKey: profile.channels,
            AVEncoderBitRateKey: overrides.resolvedAudioBitrate(),
        ]
        guard writer.canApply(outputSettings: aacSettings, forMediaType: .audio) else {
            return nil
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings)
        output.alwaysCopiesSampleData = false
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { return nil }
        reader.add(output)
        writer.add(input)
        return AudioPipe(output: output, input: input)
    }

    static func isStillImageTime(_ item: AVMetadataItem) -> Bool {
        item.identifier?.rawValue == "mdta/com.apple.quicktime.still-image-time"
    }

    static func isStillImageTransform(_ item: AVMetadataItem) -> Bool {
        guard let id = item.identifier?.rawValue else { return false }
        return id == "mdta/com.apple.quicktime.live-photo-still-image-transform"
            || id == "mdta/com.apple.quicktime.live-photo-still-image-transform-reference-dimensions"
    }
}
