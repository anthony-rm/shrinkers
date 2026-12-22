import AppKit
import AVKit
import ShrinkersCore
import SwiftUI

/// Compressed-copy review gate. Each item is a before/after comparison with a
/// draggable wipe bar; Enter opens the Keepers-style full-window preview mode
/// with the same bar and keyboard navigation.
struct PreviewView: View {
    @ObservedObject var model: ShrinkersFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let item = model.previewViewedItem {
                if model.previewFullscreen {
                    FullscreenPreviewContent(model: model, item: item)
                        .transition(.opacity)
                } else {
                    StandardPreviewContent(model: model, item: item)
                        .transition(.opacity)
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.previewFullscreen)
    }
}

private struct PreviewKeyCatcher: ViewModifier {
    @ObservedObject var model: ShrinkersFlow
    @ObservedObject var controller: ComparisonController

    func body(content: Content) -> some View {
        content.background(
            KeyDownBridge(
                onSpace: { controller.togglePlayback() },
                onLeft: { model.previewFocusPrevious() },
                onRight: { model.previewFocusNext() },
                onUp: { model.previewFocusPreviousKind() },
                onDown: { model.previewFocusNextKind() },
                onReturn: { model.togglePreviewFullscreen() },
                onEscape: { model.closePreviewFullscreen() },
                onSwipeLeft: { model.previewFocusNext() },
                onSwipeRight: { model.previewFocusPrevious() }
            )
            .frame(width: 0, height: 0)
        )
    }
}

private struct StandardPreviewContent: View {
    @ObservedObject var model: ShrinkersFlow
    let item: PreparedItem
    @StateObject private var controller = ComparisonController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BeforeAfterComparison(item: item, controller: controller)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: 340)
            PreparedFactsStrip(item: item)
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .navigationTitle("Review compressed copy")
        .navigationSubtitle("\(DisplayFormat.mediaTitle(for: item.asset)) · \(localized("Item %d of %d", model.previewViewedIndex + 1, model.previewQueue.count))")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if item.asset.hasAdjustments {
                    Text(localized("Edited"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if item.asset.isFavorite {
                    Label(localized("Favorite"), systemImage: "heart.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(item.preset.title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .modifier(PreviewKeyCatcher(model: model, controller: controller))
        .onDisappear { controller.teardown() }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(localized("Item %d of %d", model.previewViewedIndex + 1, model.previewQueue.count))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.leading, 4)
                if model.previewRemainingCount > 1 {
                    Divider().frame(height: 20)
                    Button("Keep all remaining") { model.keepAllRemainingPreviews() }
                        .nativeBarButton()
                        .disabled(model.isApplyingPreviewDecision)
                    Button("Replace all remaining") {
                        Task { await model.approveAllRemainingPreviews() }
                    }
                    .nativeBarButton()
                    .disabled(model.isApplyingPreviewDecision)
                }
                if model.isApplyingPreviewDecision {
                    ProgressView()
                        .controlSize(.small)
                    Text("Replacing in Photos…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Divider().frame(height: 20)
                Button("Keep Original") {
                    model.keepPreviewViewed()
                }
                .nativeBarButton()
                .disabled(model.isApplyingPreviewDecision)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
            Button("Replace Original") {
                Task { await model.approvePreviewViewed() }
            }
            .nativeProminentButton()
            .controlSize(.large)
            .disabled(model.isApplyingPreviewDecision)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }
}

private struct FullscreenPreviewContent: View {
    @ObservedObject var model: ShrinkersFlow
    let item: PreparedItem
    @StateObject private var controller = ComparisonController()

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                BeforeAfterComparison(item: item, controller: controller)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBar
            }
        }
        .preferredColorScheme(.dark)
        .modifier(PreviewKeyCatcher(model: model, controller: controller))
        .onDisappear { controller.teardown() }
        .accessibilityElement(children: .contain)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(localized("%d of %d", model.previewViewedIndex + 1, model.previewQueue.count))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Text(DisplayFormat.mediaTitle(for: item.asset))
                    .font(.callout.weight(.medium))
                if item.asset.hasAdjustments { Badge(text: localized("Edited")) }
                if item.asset.isFavorite { Badge(text: localized("Favorite")) }
                Divider().frame(height: 20)
                Button(localized("Close")) { model.closePreviewFullscreen() }
                    .nativeBarButton()
                    .help(localized("Close preview (Esc)"))
                    .accessibilityLabel(localized("Close"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if model.previewRemainingCount > 1 {
                    Button("Keep all remaining") { model.keepAllRemainingPreviews() }
                        .nativeBarButton()
                        .disabled(model.isApplyingPreviewDecision)
                    Button("Replace all remaining") {
                        Task { await model.approveAllRemainingPreviews() }
                    }
                    .nativeBarButton()
                    .disabled(model.isApplyingPreviewDecision)
                    Divider().frame(height: 20)
                }
                if model.isApplyingPreviewDecision {
                    ProgressView()
                        .controlSize(.small)
                    Text("Replacing in Photos…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Keep Original") {
                    model.keepPreviewViewed()
                }
                .nativeBarButton()
                .disabled(model.isApplyingPreviewDecision)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
            Button("Replace Original") {
                Task { await model.approvePreviewViewed() }
            }
            .nativeProminentButton()
            .controlSize(.large)
            .disabled(model.isApplyingPreviewDecision)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }
}

final class ZoomCanvasView: NSView {
    private var image: NSImage?
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var didFit = false
    private var lastDragPoint: NSPoint?
    private(set) var imageURL: URL?
    private(set) var imageIdentity: String?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func load(url: URL) {
        imageURL = url
        imageIdentity = url.path
        image = NSImage(contentsOf: url)
        didFit = false
        zoom = 1
        offset = .zero
        needsDisplay = true
    }

    func load(image newImage: NSImage, identity: String) {
        imageURL = nil
        imageIdentity = identity
        image = newImage
        didFit = false
        zoom = 1
        offset = .zero
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        fitIfNeeded()
    }

    private var fitZoom: CGFloat {
        guard let image, image.size.width > 0, image.size.height > 0,
              bounds.width > 1, bounds.height > 1 else { return 1 }
        return min(1, max(0.05, min(bounds.width / image.size.width, bounds.height / image.size.height)))
    }

    private func fitIfNeeded() {
        guard !didFit, image != nil, bounds.width > 1, bounds.height > 1 else { return }
        didFit = true
        zoom = fitZoom
        offset = .zero
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let size = NSSize(width: image.size.width * zoom, height: image.size.height * zoom)
        let origin = NSPoint(
            x: (bounds.width - size.width) / 2 + offset.x,
            y: (bounds.height - size.height) / 2 + offset.y
        )
        image.draw(
            in: NSRect(origin: origin, size: size),
            from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue]
        )
    }

    private func clampOffset() {
        guard let image else { return }
        let maxX = max(0, (image.size.width * zoom - bounds.width) / 2)
        let maxY = max(0, (image.size.height * zoom - bounds.height) / 2)
        offset.x = min(maxX, max(-maxX, offset.x))
        offset.y = min(maxY, max(-maxY, offset.y))
    }

    private func zoom(at point: NSPoint, factor: CGFloat) {
        guard let image else { return }
        let old = zoom
        let next = max(fitZoom, min(12, zoom * factor))
        guard next != old else { return }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let oldOrigin = NSPoint(
            x: center.x - image.size.width * old / 2 + offset.x,
            y: center.y - image.size.height * old / 2 + offset.y
        )
        let local = NSPoint(x: (point.x - oldOrigin.x) / old, y: (point.y - oldOrigin.y) / old)
        let newOrigin = NSPoint(x: point.x - local.x * next, y: point.y - local.y * next)
        zoom = next
        offset = CGPoint(
            x: newOrigin.x - center.x + image.size.width * next / 2,
            y: newOrigin.y - center.y + image.size.height * next / 2
        )
        clampOffset()
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        zoom(at: convert(event.locationInWindow, from: nil), factor: 1 + event.magnification)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let factor = max(0.5, min(1.5, 1 + event.scrollingDeltaY * 0.01))
            zoom(at: convert(event.locationInWindow, from: nil), factor: factor)
        } else if zoom > fitZoom * 1.01 {
            offset.x -= event.scrollingDeltaX
            offset.y -= event.scrollingDeltaY
            clampOffset()
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if zoom > fitZoom * 1.05 {
                zoom = fitZoom
                offset = .zero
                needsDisplay = true
            } else {
                zoom(at: point, factor: 2 / max(zoom, 0.001))
            }
            return
        }
        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDragPoint, zoom > fitZoom * 1.01 else { return }
        let current = convert(event.locationInWindow, from: nil)
        offset.x += current.x - last.x
        offset.y += current.y - last.y
        lastDragPoint = current
        clampOffset()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
    }
}

struct VideoPreviewView: NSViewRepresentable {
    let url: URL
    /// Preview stage turns this on so selecting a video starts it immediately;
    /// the side-by-side original/compressed panes leave playback manual.
    var autoPlay: Bool = false

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        let player = AVPlayer(url: url)
        view.player = player
        if autoPlay { player.play() }
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        let current = (nsView.player?.currentItem?.asset as? AVURLAsset)?.url
        if current != url {
            nsView.player?.pause()
            let player = AVPlayer(url: url)
            nsView.player = player
            if autoPlay { player.play() }
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}
