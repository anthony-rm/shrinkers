import AppKit
import AVFoundation
import ImageIO
import ShrinkersCore
import ShrinkersPhotoKit
import SwiftUI

/// Observable box for the asynchronous preview load. A reference type keeps
/// the SwiftUI macros out of this file (the CLT build has no SwiftUIMacros
/// plugin); existing views use the same ObservableObject pattern.
@MainActor
final class AssetPreviewState: ObservableObject {
    @Published var image: NSImage?
    @Published var videoAsset: AVAsset?
    @Published var localVideoURL: URL?
    @Published var liveMotionURL: URL?
    @Published var isLoadingLiveMotion = false
    @Published var isLoading = true
}

@MainActor
final class ThumbnailState: ObservableObject {
    @Published var image: NSImage?
}

/// The single review stage: the original preview plus Compress, the encode
/// progress, then the side-by-side comparison with the decision and variant
/// controls. Nothing in the library changes here.
struct AssetPreviewStage: View {
    @ObservedObject var model: ShrinkersFlow
    let asset: AssetSnapshot
    @StateObject private var state = AssetPreviewState()
    @StateObject private var comparison = ComparisonController()
    @StateObject private var liveStage = LivePhotoStageState()
    @StateObject private var trimStage = TrimStageState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var availableVideoSource: VideoPreviewSource? {
        if let videoAsset = state.videoAsset { return .asset(videoAsset) }
        if let localVideoURL = state.localVideoURL { return .url(localVideoURL) }
        return nil
    }

    private var context: String {
        model.sourceIsFolder ? "folder" : (DemoMode.isActive ? "demo" : "photos")
    }

    private var cacheKey: String {
        "\(context)|\(asset.localIdentifier)"
    }

    private var preparedPreview: PreparedItem? {
        guard let preview = model.focusedPreview,
              preview.asset.localIdentifier == asset.localIdentifier else { return nil }
        return preview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            previewArea
            statusLine
            footer
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .nativeGlassCard(cornerRadius: GlassCorners.card)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: preparedPreview?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.isCompressingFocused)
        .contextMenu {
            Button(localized("Delete…")) { model.requestDeletion(of: asset) }
        }
        .task(id: cacheKey) {
            await loadPreview()
        }
        .onChange(of: preparedPreview?.id) { _ in
            if preparedPreview == nil { comparison.teardown() }
        }
        .onDisappear { comparison.teardown() }
        .sheet(isPresented: $liveStage.sheetPresented) {
            LivePhotoActionSheet(
                action: liveStage.action, state: state,
                onCancel: { liveStage.sheetPresented = false },
                onPreview: { action, frameTime in
                    liveStage.sheetPresented = false
                    Task { await model.chooseLivePhotoAction(action, stillFrameTime: frameTime) }
                }
            )
        }
        .sheet(isPresented: $trimStage.sheetPresented) {
            if let source = trimStage.source ?? availableVideoSource {
                VideoTrimSheet(
                    asset: asset, source: source, model: model,
                    onCancel: { trimStage.sheetPresented = false },
                    onTrim: { range in
                        trimStage.sheetPresented = false
                        Task { await model.trimFocused(range: range) }
                    }
                )
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(DisplayFormat.mediaTitle(for: asset))
                        .font(.headline)
                    if asset.hasAdjustments { Badge(text: localized("Edited")) }
                    if asset.isFavorite { Badge(text: localized("Favorite")) }
                    if model.isKept(asset) { Badge(text: localized("Kept")) }
                    if model.isReplaceMarked(asset) { Badge(text: localized("Replace")) }
                    if model.isPendingVerification(asset) { Badge(text: localized("To verify")) }
                }
                if let date = asset.creationDate {
                    Text(DisplayFormat.date(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(sizeText)
                    .font(.callout.weight(.medium).monospacedDigit())
                Text(DisplayFormat.projectedLine(for: asset, preset: model.preset, overrides: model.encodingOverrides))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var previewArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: GlassCorners.media).fill(Color.black.opacity(0.07))
            if let prepared = preparedPreview {
                if prepared.trimRange != nil {
                    // A trimmed copy is a different timeline from the original,
                    // so a synced side-by-side would show mismatched moments;
                    // the trimmed copy plays on its own instead.
                    VideoPreviewPlayer(
                        source: .url(prepared.copyURL),
                        identity: "trimmed|\(prepared.id)|\(prepared.copyBytes)",
                        autoPlay: true
                    )
                    .transition(.opacity)
                } else {
                    ComparisonView(item: prepared, style: model.comparisonStyle, controller: comparison)
                        .transition(.opacity)
                }
            } else if let videoAsset = state.videoAsset {
                VideoPreviewPlayer(source: .asset(videoAsset), identity: cacheKey)
            } else if let localVideoURL = state.localVideoURL {
                VideoPreviewPlayer(source: .url(localVideoURL), identity: cacheKey, autoPlay: true)
            } else if let image = state.image {
                ZoomableLoadedImageView(image: image, identity: cacheKey)
            } else if state.isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(localized("Loading preview…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: asset.kind == .video ? "video" : "photo")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(localized("Preview unavailable"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if model.isCompressingFocused {
                RoundedRectangle(cornerRadius: GlassCorners.media).fill(Color.black.opacity(0.22))
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(model.focusedCompressionLabel)
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .nativeGlassPill()
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: 160)
        .clipShape(RoundedRectangle(cornerRadius: GlassCorners.media))
    }

    @ViewBuilder
    private var statusLine: some View {
        if let prepared = preparedPreview {
            PreparedFactsStrip(item: prepared)
        } else if let failure = model.focusedPreviewFailure {
            Text(failure)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if asset.kind == .livePhoto && !asset.hasAdjustments {
            EmptyView()
        } else if let reason = DisplayFormat.skippedReason(
            for: asset, preset: model.preset, overrides: model.encodingOverrides
        ) {
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                model.openFullScreenComparison()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .nativeIconButton()
            .controlSize(.large)
            .disabled(!model.canOpenFullScreenComparison)
            .help(localized("Full Screen (⇧⌘F)"))
            .accessibilityLabel(localized("Full Screen"))
            Spacer(minLength: 8)
            if preparedPreview != nil {
                Button(model.isKept(asset) ? localized("Kept") : localized("Keep")) {
                    model.keepFocused()
                }
                .nativeButton()
                .controlSize(.large)
                .disabled(model.isCompressingFocused || model.isKept(asset)
                          || model.isReplaceMarked(asset))
                .help(localized("Keep the original (K)"))
                if model.fastMode {
                    Button {
                        Task { await model.requestCommit() }
                    } label: {
                        Label(
                            ReportBar.commitTitle(
                                count: model.markedReplacementCount,
                                savings: model.markedReplacementSavedBytes
                            ),
                            systemImage: "arrow.down.right.and.arrow.up.left"
                        )
                    }
                    .nativeProminentButton()
                    .controlSize(.large)
                    .disabled(!model.canCommitReplacements)
                    .help(model.photosReplacementBlockedReason
                          ?? localized("Replace every compressed original with its verified copy"))
                } else {
                    Button {
                        model.markFocusedForReplacement()
                    } label: {
                        Label(
                            localized("Replace"),
                            systemImage: model.isReplaceMarked(asset) ? "checkmark" : "arrow.down.right.and.arrow.up.left"
                        )
                    }
                    .nativeProminentButton()
                    .controlSize(.large)
                    .disabled(!model.canReplaceFocused || model.isReplaceMarked(asset))
                    .help(model.photosReplacementBlockedReason ?? localized("Mark this copy to replace the original (R)"))
                }
            } else {
                Button {
                    model.requestDeletion(of: asset)
                } label: {
                    Label(localized("Delete…"), systemImage: "trash")
                }
                .nativeButton()
                .controlSize(.large)
                .disabled(model.isDeleting || model.isCompressingAny)
                variantButtons
                Button(model.isKept(asset) ? localized("Kept") : localized("Keep")) {
                    model.keepFocused()
                }
                .nativeButton()
                .controlSize(.large)
                .disabled(model.isCompressingFocused || model.isKept(asset) || !model.isWalkMember(asset))
                .help(localized("Keep the original (K)"))
                Button(localized("Compress")) {
                    Task { await model.compressFocused() }
                }
                .nativeProminentButton()
                .controlSize(.large)
                .disabled(!model.canCompressFocused)
                .help(localized("Compress this item into a verified copy (C)"))
            }
        }
    }

    @ViewBuilder
    private var variantButtons: some View {
        if asset.kind == .livePhoto && !asset.hasAdjustments {
            Button(localized("Convert to Still")) {
                liveStage.open(.convertToStill)
            }
            .nativeButton()
            .controlSize(.large)
            .disabled(!model.canChooseLivePhotoAction)
            Button(localized("Compress Live Photo")) {
                liveStage.open(.compressLivePhoto)
            }
            .nativeButton()
            .controlSize(.large)
            .disabled(!model.canChooseLivePhotoAction)
        } else if asset.kind == .video {
            Button(localized("Trim…")) {
                trimStage.source = availableVideoSource
                trimStage.sheetPresented = true
            }
            .nativeButton()
            .controlSize(.large)
            .disabled(!model.canTrimFocusedAsset || availableVideoSource == nil)
            .help(localized("Cut the video to a shorter range and compress that copy."))
        }
    }

    private var sizeText: String {
        guard let size = asset.knownByteSize else { return localized("Unknown size") }
        return DisplayFormat.bytes(size)
    }

    private func loadPreview() async {
        state.image = nil
        state.videoAsset = nil
        state.localVideoURL = nil
        state.liveMotionURL = nil
        state.isLoadingLiveMotion = false
        state.isLoading = true

        if model.sourceIsFolder {
            let url = URL(fileURLWithPath: asset.localIdentifier)
            if asset.kind == .video {
                state.localVideoURL = url
            } else {
                state.image = Self.downsampledImage(at: url, maxPixelSize: 2400)
            }
            state.isLoading = false
            return
        }

        if DemoMode.isActive {
            if let url = await DemoMode.previewFile(for: asset), !Task.isCancelled {
                if asset.kind == .video {
                    state.localVideoURL = url
                } else {
                    state.image = Self.downsampledImage(at: url, maxPixelSize: 1600)
                }
            }
            if asset.kind == .livePhoto && !asset.hasAdjustments {
                state.isLoadingLiveMotion = true
                state.liveMotionURL = await DemoMode.liveMotionPreviewFile()
                state.isLoadingLiveMotion = false
            }
            state.isLoading = false
            return
        }

        if asset.kind == .video {
            async let poster = PhotoKitPreviewLoader.shared.previewImage(
                for: asset.localIdentifier, maxPixelSize: 2400
            )
            async let video = PhotoKitPreviewLoader.shared.videoAsset(for: asset.localIdentifier)
            let (loadedImage, loadedVideo) = await (poster, video)
            guard !Task.isCancelled else { return }
            state.image = loadedImage
            state.videoAsset = loadedVideo
        } else if asset.kind == .livePhoto && !asset.hasAdjustments {
            state.isLoadingLiveMotion = true
            async let still = PhotoKitPreviewLoader.shared.previewImage(
                for: asset.localIdentifier, maxPixelSize: 2400
            )
            async let motion = PhotoKitPreviewLoader.shared.liveMotionURL(
                for: asset.localIdentifier
            )
            let (loadedImage, loadedMotion) = await (still, motion)
            guard !Task.isCancelled else { return }
            state.image = loadedImage
            state.liveMotionURL = loadedMotion
            state.isLoadingLiveMotion = false
        } else {
            let loaded = await PhotoKitPreviewLoader.shared.previewImage(
                for: asset.localIdentifier, maxPixelSize: 2400
            )
            guard !Task.isCancelled else { return }
            state.image = loaded
        }
        state.isLoading = false
    }

    fileprivate static func downsampledImage(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(contentsOf: url)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Small thumbnail shown in the walk list.
struct AssetThumbnailView: View {
    let asset: AssetSnapshot
    let isFolder: Bool
    let isDemo: Bool
    let size: CGFloat
    @StateObject private var state = ThumbnailState()

    private var cacheKey: String {
        "\(isFolder ? "folder" : (isDemo ? "demo" : "photos"))|\(asset.localIdentifier)"
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.08))
            if let image = state.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                Image(systemName: asset.kind.symbolName)
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .bottomTrailing) {
            if asset.kind == .video {
                Image(systemName: "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Circle().fill(Color.black.opacity(0.6)))
                    .padding(3)
            }
        }
        .task(id: cacheKey) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        state.image = nil
        if isFolder {
            let url = URL(fileURLWithPath: asset.localIdentifier)
            state.image = AssetPreviewStage.downsampledImage(at: url, maxPixelSize: size * 2)
        } else if isDemo {
            if let url = await DemoMode.previewFile(for: asset), !Task.isCancelled {
                state.image = AssetPreviewStage.downsampledImage(at: url, maxPixelSize: size * 2)
            }
        } else {
            let loaded = await PhotoKitPreviewLoader.shared.thumbnail(
                for: asset.localIdentifier, pixelSize: size * 2
            )
            guard !Task.isCancelled else { return }
            state.image = loaded
        }
    }
}

/// NSImage-backed zoom canvas (reuses the single-item zoom behaviour).
struct ZoomableLoadedImageView: NSViewRepresentable {
    let image: NSImage
    let identity: String

    func makeNSView(context: Context) -> ZoomCanvasView {
        let view = ZoomCanvasView()
        view.load(image: image, identity: identity)
        return view
    }

    func updateNSView(_ nsView: ZoomCanvasView, context: Context) {
        if nsView.imageIdentity != identity {
            nsView.load(image: image, identity: identity)
        }
    }
}
