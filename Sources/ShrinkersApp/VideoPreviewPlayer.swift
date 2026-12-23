import AppKit
import AVFoundation
import AVKit
import ShrinkersCore
import SwiftUI

/// Source for a single-video preview: a PhotoKit asset (streamed through
/// PhotoKit) or a local file (folder source and demo media).
enum VideoPreviewSource {
    case asset(AVAsset)
    case url(URL)
}

/// Playback state for one preview video. Mirrors `ComparisonController`'s
/// single-clock behaviour (periodic time updates at 10 Hz, pause while
/// scrubbing, resume on release) without the comparison's second player.
@MainActor
final class VideoPreviewController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var canPlay = false

    private(set) var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var durationTask: Task<Void, Never>?
    private var wasPlayingBeforeScrub = false

    func attach(player: AVPlayer, autoPlay: Bool) {
        detach()
        self.player = player
        player.actionAtItemEnd = .pause
        canPlay = true
        isPlaying = false
        currentTime = 0
        duration = 0

        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.timeDidAdvance(time.seconds)
            }
        }
        if let item = player.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reachedEnd()
                }
            }
            durationTask = Task { @MainActor [weak self, weak player] in
                guard let self, let player else { return }
                if let loaded = try? await player.currentItem?.asset.load(.duration),
                   loaded.isNumeric, loaded.seconds > 0,
                   player === self.player {
                    self.duration = loaded.seconds
                }
            }
        }
        if autoPlay { play() }
    }

    func detach() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        durationTask?.cancel()
        durationTask = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        canPlay = false
        isPlaying = false
        currentTime = 0
        duration = 0
        wasPlayingBeforeScrub = false
    }

    func play() {
        guard canPlay, let player else { return }
        if duration > 0, currentTime >= duration - 0.05 {
            seek(to: 0)
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func togglePlayback() {
        guard canPlay else { return }
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: TimeInterval) {
        guard canPlay, let player else { return }
        let clamped = min(max(0, seconds), max(duration, 0))
        currentTime = clamped
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        )
    }

    func beginScrub() {
        wasPlayingBeforeScrub = isPlaying
        if isPlaying { pause() }
    }

    func endScrub() {
        let resume = wasPlayingBeforeScrub
        wasPlayingBeforeScrub = false
        if resume { play() }
    }

    private func timeDidAdvance(_ seconds: TimeInterval) {
        if seconds.isFinite {
            currentTime = max(0, seconds)
        }
        if duration <= 0 {
            let known = player?.currentItem?.duration.seconds ?? 0
            if known.isFinite, known > 0 {
                duration = known
            }
        }
    }

    private func reachedEnd() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        if duration > 0 { currentTime = duration }
    }
}

/// AppKit layer host for the preview video. Native AVKit transport controls
/// are disabled: the inline bar auto-hid whenever the pointer moved onto it,
/// so the preview draws its own always-visible bar over the player.
struct VideoPreviewCanvas: NSViewRepresentable {
    let source: VideoPreviewSource
    let identity: String
    let autoPlay: Bool
    let controller: VideoPreviewController

    final class Coordinator {
        var identity: String?
        weak var controller: VideoPreviewController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        context.coordinator.controller = controller
        configure(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        context.coordinator.controller = controller
        configure(nsView, coordinator: context.coordinator)
    }

    private func configure(_ view: AVPlayerView, coordinator: Coordinator) {
        guard coordinator.identity != identity else { return }
        coordinator.identity = identity
        view.player?.pause()
        view.player?.replaceCurrentItem(with: nil)

        let player: AVPlayer
        switch source {
        case .asset(let asset):
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        case .url(let url):
            player = AVPlayer(url: url)
        }
        view.player = player
        controller.attach(player: player, autoPlay: autoPlay)
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.controller?.detach()
        nsView.player?.pause()
        nsView.player?.replaceCurrentItem(with: nil)
        nsView.player = nil
    }
}

/// Full preview video with persistent bottom transport controls. Pass
/// `externalController` when the owner needs to seek the frame itself.
struct VideoPreviewPlayer: View {
    let source: VideoPreviewSource
    let identity: String
    var autoPlay: Bool = true
    var externalController: VideoPreviewController?
    @StateObject private var controller = VideoPreviewController()

    private var activeController: VideoPreviewController { externalController ?? controller }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VideoPreviewCanvas(
                source: source, identity: identity, autoPlay: autoPlay, controller: activeController
            )
            VideoPreviewTransport(controller: activeController)
                .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { activeController.detach() }
    }
}

private struct VideoPreviewTransport: View {
    @ObservedObject var controller: VideoPreviewController

    var body: some View {
        HStack(spacing: 8) {
            Button {
                controller.togglePlayback()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            .disabled(!controller.canPlay)
            .help(controller.isPlaying ? localized("Pause") : localized("Play"))
            .accessibilityLabel(controller.isPlaying ? localized("Pause") : localized("Play"))

            Text(DisplayFormat.duration(controller.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 34, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { min(controller.currentTime, max(controller.duration, 0.1)) },
                    set: { controller.seek(to: $0) }
                ),
                in: 0...max(controller.duration, 0.1),
                onEditingChanged: { editing in
                    if editing { controller.beginScrub() } else { controller.endScrub() }
                }
            )
            .frame(width: 160)
            .disabled(!controller.canPlay)

            Text(DisplayFormat.duration(controller.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary.opacity(0.8))
                .frame(minWidth: 34, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .nativeGlassPill()
        .allowsHitTesting(true)
    }
}
