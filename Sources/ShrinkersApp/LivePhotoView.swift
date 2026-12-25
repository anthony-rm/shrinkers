import AppKit
import AVFoundation
import QuartzCore
import ShrinkersCore
import SwiftUI

@MainActor
final class LivePhotoStageState: ObservableObject {
    @Published var sheetPresented = false
    @Published var action: LivePhotoAction = .convertToStill

    func open(_ action: LivePhotoAction) {
        self.action = action
        sheetPresented = true
    }
}

@MainActor
final class LivePhotoPickerModel: ObservableObject {
    @Published var usesMotionFrame = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var isPlaying = false
    private(set) var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var durationTask: Task<Void, Never>?

    func attachIfNeeded(url: URL?) {
        guard player == nil, let url else { return }
        let player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        self.player = player
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.currentTime = max(0, seconds) }
            }
        }
        if let item = player.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isPlaying = false
                    self.currentTime = self.duration
                }
            }
        }
        durationTask = Task { @MainActor [weak self, weak player] in
            let asset = AVURLAsset(url: url)
            let loaded = try? await asset.load(.duration)
            guard let self, let player, self.player === player else { return }
            let seconds = loaded?.seconds ?? 0
            self.duration = seconds.isFinite ? max(0, seconds) : 0
            if self.duration > 0, self.currentTime == 0 {
                self.scrub(to: self.duration * 0.5)
            }
        }
    }

    func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            pause()
        } else {
            if duration > 0, currentTime >= duration - 0.05 {
                scrub(to: 0)
            }
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func scrub(to time: TimeInterval) {
        guard let player else { return }
        pause()
        let clamped = min(max(0, time), max(duration, 0))
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func teardown() {
        durationTask?.cancel()
        durationTask = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
    }
}

/// Native sheet for the two Live Photo outcomes. The motion-frame option lets
/// the user scrub the paired clip and use its current frame as the new still.
struct LivePhotoActionSheet: View {
    let action: LivePhotoAction
    @ObservedObject var state: AssetPreviewState
    let onCancel: () -> Void
    let onPreview: (LivePhotoAction, TimeInterval?) -> Void
    @StateObject private var picker = LivePhotoPickerModel()

    private var title: String {
        switch action {
        case .convertToStill: return localized("Convert to Still")
        case .compressLivePhoto: return localized("Compress Live Photo")
        }
    }

    private var canPreview: Bool {
        if !picker.usesMotionFrame { return true }
        return picker.player != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            Picker("", selection: Binding(
                get: { picker.usesMotionFrame },
                set: { newValue in
                    picker.usesMotionFrame = newValue
                    if newValue {
                        picker.attachIfNeeded(url: state.liveMotionURL)
                    } else {
                        picker.pause()
                    }
                }
            )) {
                Text(localized("Original Photo")).tag(false)
                Text(localized("Motion Frame")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ZStack {
                RoundedRectangle(cornerRadius: GlassCorners.media)
                    .fill(Color.black.opacity(0.82))
                if picker.usesMotionFrame {
                    if let player = picker.player {
                        MotionPlayerLayerView(player: player)
                            .clipShape(RoundedRectangle(cornerRadius: GlassCorners.media))
                    } else if state.isLoadingLiveMotion {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "video.slash")
                                .font(.system(size: 24, weight: .light))
                                .foregroundStyle(.secondary)
                            Text(localized("The Live Photo's motion clip isn't available."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let image = state.image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: GlassCorners.media))
                } else if state.isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 300)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: GlassCorners.media))

            if picker.usesMotionFrame && picker.player != nil {
                HStack(spacing: 10) {
                    Button {
                        picker.togglePlayback()
                    } label: {
                        Image(systemName: picker.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(picker.isPlaying ? localized("Pause") : localized("Play"))
                    .accessibilityLabel(picker.isPlaying ? localized("Pause") : localized("Play"))
                    Slider(
                        value: Binding(
                            get: { picker.currentTime },
                            set: { picker.scrub(to: $0) }
                        ),
                        in: 0...max(picker.duration, 0.01)
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .nativeGlassPill()
            }

            HStack(spacing: 10) {
                Spacer()
                Button(localized("Cancel")) { onCancel() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
                Button(localized("Compress")) {
                    if picker.usesMotionFrame {
                        guard picker.player != nil else { return }
                        picker.pause()
                        onPreview(action, picker.currentTime)
                    } else {
                        onPreview(action, nil)
                    }
                }
                .nativeProminentButton()
                .keyboardShortcut(.defaultAction)
                .disabled(!canPreview)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { picker.attachIfNeeded(url: state.liveMotionURL) }
        .onChange(of: state.liveMotionURL) { url in
            picker.attachIfNeeded(url: url)
        }
        .onDisappear { picker.teardown() }
    }
}

private struct MotionPlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> MotionPlayerHostView {
        let view = MotionPlayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: MotionPlayerHostView, context: Context) {
        nsView.playerLayer.player = player
    }
}

private final class MotionPlayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
