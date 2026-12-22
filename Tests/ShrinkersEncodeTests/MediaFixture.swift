import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FixtureError: Error {
    case failed(String)
}

enum AudioFixtureCodec {
    case aac
    case pcm
}

enum MediaFixture {
    static func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-encode-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: - Video

    static func makeVideo(
        at url: URL,
        width: Int = 320,
        height: Int = 180,
        fps: Int32 = 30,
        duration: Double = 2,
        bitrate: Int = 5_000_000,
        rotate: Bool = false,
        withAudio: Bool = true,
        audioSampleRate: Double = 44_100,
        audioChannels: Int = 2,
        audioCodec: AudioFixtureCodec = .aac
    ) async throws {
        let root = url.deletingLastPathComponent()
        let videoOnlyURL = root.appendingPathComponent("video-only-\(UUID().uuidString).mov")
        try await writeVideoOnly(at: videoOnlyURL, width: width, height: height, fps: fps,
                                 duration: duration, bitrate: bitrate, rotate: rotate)

        guard withAudio else {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: videoOnlyURL, to: url)
            return
        }

        let audioURL = root.appendingPathComponent("audio-\(UUID().uuidString).caf")
        try writeAudio(
            at: audioURL, duration: duration,
            sampleRate: audioSampleRate, channels: audioChannels
        )

        let videoAsset = AVURLAsset(url: videoOnlyURL)
        let audioAsset = AVURLAsset(url: audioURL)
        let composition = AVMutableComposition()
        let videoDuration = try await videoAsset.load(.duration)

        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ), let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioTrack = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
              ), let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw FixtureError.failed("couldn't build the fixture composition")
        }

        try videoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: videoDuration), of: sourceVideo, at: .zero
        )
        let audioDuration = try await audioAsset.load(.duration)
        let insertedAudio = CMTimeMinimum(videoDuration, audioDuration)
        try audioTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: insertedAudio), of: sourceAudio, at: .zero
        )

        try? FileManager.default.removeItem(at: url)
        let preset = audioCodec == .pcm
            ? AVAssetExportPresetPassthrough
            : AVAssetExportPresetHighestQuality
        guard let export = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw FixtureError.failed("couldn't create an export session")
        }
        export.outputURL = url
        export.outputFileType = .mov
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously {
                continuation.resume()
            }
        }
        guard export.status == .completed else {
            throw FixtureError.failed("fixture export failed: \(export.error?.localizedDescription ?? "unknown")")
        }
        try? FileManager.default.removeItem(at: videoOnlyURL)
        try? FileManager.default.removeItem(at: audioURL)
    }

    private static func writeVideoOnly(
        at url: URL, width: Int, height: Int, fps: Int32,
        duration: Double, bitrate: Int, rotate: Bool
    ) async throws {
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
        if rotate {
            input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        }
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
        guard let pool else { throw FixtureError.failed("no pixel buffer pool") }

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let frameCount = max(1, Int(duration * Double(fps)))
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            guard let buffer = pixelBuffer else { throw FixtureError.failed("no pixel buffer") }
            fillNoise(buffer, seed: UInt64(frame + 1))
            let time = CMTime(value: CMTimeValue(frame), timescale: fps)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw FixtureError.failed("couldn't append frame \(frame)")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw FixtureError.failed("fixture writer failed: \(writer.error?.localizedDescription ?? "unknown")")
        }
    }

    private static func writeAudio(
        at url: URL, duration: Double, sampleRate: Double, channels: Int
    ) throws {
        try? FileManager.default.removeItem(at: url)
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: AVAudioChannelCount(channels)
        ) else {
            throw FixtureError.failed("no audio format")
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(duration * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw FixtureError.failed("no audio buffer")
        }
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for index in 0..<Int(frames) {
                data[index] = Float(sin(2 * Double.pi * 440 * Double(index) / sampleRate) * 0.3)
            }
        }
        try file.write(from: buffer)
    }

    static func audioFacts(at url: URL) async throws -> (format: FourCharCode, sampleRate: Double, channels: Int)? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let format = try await track.load(.formatDescriptions).first else { return nil }
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        return (
            CMFormatDescriptionGetMediaSubType(format),
            asbd?.mSampleRate ?? 0,
            Int(asbd?.mChannelsPerFrame ?? 0)
        )
    }

    static func audioPayloadBytes(at url: URL) async throws -> Data {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            return Data()
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return Data() }
        reader.add(output)
        reader.startReading()
        var result = Data()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                block, atOffset: 0, lengthAtOffsetOut: nil,
                totalLengthOut: &length, dataPointerOut: &pointer
            )
            if status == kCMBlockBufferNoErr, let pointer, length > 0 {
                result.append(Data(bytes: pointer, count: length))
            }
        }
        return result
    }

    private static func fillNoise(_ buffer: CVPixelBuffer, seed: UInt64) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let width = CVPixelBufferGetWidth(buffer)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        for row in 0..<height {
            let rowPointer = pointer + row * bytesPerRow
            for column in 0..<(width * 4) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                rowPointer[column] = UInt8(truncatingIfNeeded: state >> 33)
            }
        }
    }

    // MARK: - Photo

    static func makePhoto(
        at url: URL,
        width: Int = 1200,
        height: Int = 900,
        typeIdentifier: String = UTType.jpeg.identifier,
        quality: Double = 1.0
    ) throws {
        try? FileManager.default.removeItem(at: url)
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let data = context.data else {
            throw FixtureError.failed("no graphics context")
        }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var state: UInt64 = 0x1234_5678_9abc_def0
        for index in 0..<(width * height * 4) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            bytes[index] = UInt8(truncatingIfNeeded: state >> 33)
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, typeIdentifier as CFString, 1, nil
              ) else {
            throw FixtureError.failed("no image destination")
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 46.2,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 6.14,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: "Shrinkers test photo",
            ],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw FixtureError.failed("couldn't write the fixture photo")
        }
    }
}
