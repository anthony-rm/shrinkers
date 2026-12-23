import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import QuartzCore
import ShrinkersCore
import SwiftUI

/// Everything the comparison canvas needs for one prepared copy.
struct ComparisonInput: Equatable {
    let identity: String
    let originalURL: URL
    let copyURL: URL
    let kind: MediaKind
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: TimeInterval

    init(item: PreparedItem) {
        let outputKind = item.resolvedOutputKind
        let facts = item.originalFacts ?? item.copyFacts
        identity = item.id
        originalURL = item.original.url
        copyURL = item.copyURL
        kind = outputKind == .video ? .video : .photo
        pixelWidth = max(0, facts?.pixelWidth ?? item.asset.pixelWidth)
        pixelHeight = max(0, facts?.pixelHeight ?? item.asset.pixelHeight)
        duration = max(0, facts?.duration ?? item.asset.duration)
    }
}

/// Shared state for one comparison: divider position, playback and zoom
/// forwarding. Images publish almost nothing; videos publish time at 10 Hz so
/// the play/pause button and scrubber stay live.
@MainActor
final class ComparisonController: ObservableObject {
    @Published var divider: CGFloat = 0.5
    @Published var showsDifference = false
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var canPlay = false

    private(set) var originalPlayer: AVPlayer?
    private(set) var compressedPlayer: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private(set) var loadedIdentity: String?
    private var wasPlayingBeforeScrub = false
    weak var canvas: ComparisonCanvasView?

    func configure(_ input: ComparisonInput) {
        guard loadedIdentity != input.identity else { return }
        let existingCanvas = canvas
        teardown()
        canvas = existingCanvas
        loadedIdentity = input.identity
        showsDifference = false
        divider = 0.5
        currentTime = 0
        duration = input.duration
        guard input.kind == .video else {
            canPlay = false
            return
        }
        let original = AVPlayer(url: input.originalURL)
        let compressed = AVPlayer(url: input.copyURL)
        original.actionAtItemEnd = .pause
        compressed.actionAtItemEnd = .pause
        // Both players carry the same audio; keep only the original audible.
        compressed.isMuted = true
        originalPlayer = original
        compressedPlayer = compressed
        canPlay = true
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = original.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.timeDidAdvance(time.seconds)
            }
        }
        if let item = original.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reachedEnd()
                }
            }
        }
        play()
    }

    func play() {
        guard canPlay, let original = originalPlayer, let compressed = compressedPlayer else { return }
        if duration > 0, currentTime >= duration - 0.05 {
            seekBoth(to: 0)
            currentTime = 0
        }
        original.play()
        compressed.play()
        isPlaying = true
    }

    func pause() {
        originalPlayer?.pause()
        compressedPlayer?.pause()
        isPlaying = false
    }

    func togglePlayback() {
        guard canPlay else { return }
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: TimeInterval) {
        guard canPlay else { return }
        let clamped = min(max(0, seconds), max(duration, 0))
        currentTime = clamped
        seekBoth(to: clamped)
    }

    func beginScrub() {
        wasPlayingBeforeScrub = isPlaying
        if isPlaying {
            originalPlayer?.pause()
            compressedPlayer?.pause()
            isPlaying = false
        }
    }

    func endScrub() {
        let resume = wasPlayingBeforeScrub
        wasPlayingBeforeScrub = false
        if resume { play() }
    }

    func zoomIn() { canvas?.zoom(by: 1.4, around: nil) }
    func zoomOut() { canvas?.zoom(by: 1 / 1.4, around: nil) }
    func resetZoom() { canvas?.resetZoom() }
    func zoomToActualSize() { canvas?.zoomToActualSize() }

    func teardown() {
        if let timeObserver, let originalPlayer {
            originalPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        originalPlayer?.pause()
        compressedPlayer?.pause()
        originalPlayer?.replaceCurrentItem(with: nil)
        compressedPlayer?.replaceCurrentItem(with: nil)
        originalPlayer = nil
        compressedPlayer = nil
        loadedIdentity = nil
        canPlay = false
        isPlaying = false
        currentTime = 0
        duration = 0
        wasPlayingBeforeScrub = false
        canvas = nil
    }

    private func timeDidAdvance(_ seconds: TimeInterval) {
        if seconds.isFinite {
            currentTime = max(0, seconds)
        }
        if duration <= 0, let known = originalPlayer?.currentItem?.duration.seconds, known.isFinite, known > 0 {
            duration = known
        }
        guard isPlaying, let compressed = compressedPlayer else { return }
        let compressedSeconds = compressed.currentTime().seconds
        if compressedSeconds.isFinite, abs(compressedSeconds - currentTime) > 0.18 {
            compressed.seek(
                to: CMTime(seconds: currentTime, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero
            )
        }
    }

    private func reachedEnd() {
        guard isPlaying else { return }
        originalPlayer?.pause()
        compressedPlayer?.pause()
        isPlaying = false
        if duration > 0 { currentTime = duration }
    }

    private func seekBoth(to seconds: TimeInterval) {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        originalPlayer?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        compressedPlayer?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

// MARK: - Canvas

/// One AppKit canvas that draws the original on the left of the divider and
/// the compressed copy on the right, with the same zoom/pan transform on both
/// so the split always lines up. Videos use two AVPlayerLayers (original as
/// the clock, compressed muted and re-synced on drift).
final class ComparisonCanvasView: NSView {
    private let originalContainer = CALayer()
    private let compressedContainer = CALayer()
    private let originalMask = CALayer()
    private let compressedMask = CALayer()
    private let differenceLayer = CALayer()
    private var originalMediaLayer: CALayer?
    private var compressedMediaLayer: CALayer?
    private var originalImage: CGImage?
    private var compressedImage: CGImage?
    private(set) var input: ComparisonInput?
    private weak var controller: ComparisonController?
    private var divider: CGFloat = 0.5
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero
    private var lastDragPoint: NSPoint?

    private let minimumZoom: CGFloat = 1
    private let maximumZoom: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        for (container, mask) in [(originalContainer, originalMask), (compressedContainer, compressedMask)] {
            container.backgroundColor = NSColor.black.cgColor
            container.masksToBounds = true
            mask.backgroundColor = NSColor.white.cgColor
            container.mask = mask
            layer?.addSublayer(container)
        }
        differenceLayer.backgroundColor = NSColor.black.cgColor
        differenceLayer.contentsGravity = .resizeAspect
        differenceLayer.masksToBounds = true
        differenceLayer.isHidden = true
        layer?.addSublayer(differenceLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func layout() {
        super.layout()
        applyLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyLayout()
    }

    func configure(input: ComparisonInput, controller: ComparisonController) {
        self.controller = controller
        controller.canvas = self
        let identityChanged = self.input != input
        if identityChanged {
            self.input = input
            originalImage = nil
            compressedImage = nil
            differenceLayer.contents = nil
            differenceLayer.isHidden = true
            originalContainer.isHidden = false
            compressedContainer.isHidden = false
            removeMediaLayers()
            resetZoom()
        }
        if input.kind == .video {
            guard let originalPlayer = controller.originalPlayer,
                  let compressedPlayer = controller.compressedPlayer else { return }
            if let original = originalMediaLayer as? AVPlayerLayer,
               let compressed = compressedMediaLayer as? AVPlayerLayer,
               original.player === originalPlayer, compressed.player === compressedPlayer {
                applyLayout()
                return
            }
            removeMediaLayers()
            let original = AVPlayerLayer(player: originalPlayer)
            original.videoGravity = .resizeAspect
            let compressed = AVPlayerLayer(player: compressedPlayer)
            compressed.videoGravity = .resizeAspect
            attach(original: original, compressed: compressed)
        } else {
            if identityChanged {
                let originalImage = Self.loadImage(input.originalURL)
                let compressedImage = Self.loadImage(input.copyURL)
                self.originalImage = originalImage
                self.compressedImage = compressedImage
                let original = CALayer()
                original.contentsGravity = .resizeAspect
                original.contents = originalImage
                let compressed = CALayer()
                compressed.contentsGravity = .resizeAspect
                compressed.contents = compressedImage
                attach(original: original, compressed: compressed)
            }
            refreshPhotoMode()
        }
    }

    func refreshPhotoMode() {
        guard let input, input.kind == .photo else {
            differenceLayer.isHidden = true
            originalContainer.isHidden = false
            compressedContainer.isHidden = false
            return
        }
        guard controller?.showsDifference == true else {
            differenceLayer.isHidden = true
            originalContainer.isHidden = false
            compressedContainer.isHidden = false
            applyLayout()
            return
        }
        if differenceLayer.contents == nil,
           let originalImage, let compressedImage,
           let difference = Self.differenceImage(original: originalImage, compressed: compressedImage) {
            differenceLayer.contents = difference
        }
        let showingDifference = differenceLayer.contents != nil
        differenceLayer.isHidden = !showingDifference
        originalContainer.isHidden = showingDifference
        compressedContainer.isHidden = showingDifference
        applyLayout()
    }

    private func attach(original: CALayer, compressed: CALayer) {
        originalMediaLayer = original
        compressedMediaLayer = compressed
        originalContainer.addSublayer(original)
        compressedContainer.addSublayer(compressed)
        zoom = 1
        pan = .zero
        applyLayout()
    }

    private func removeMediaLayers() {
        for media in [originalMediaLayer, compressedMediaLayer] {
            if let video = media as? AVPlayerLayer { video.player = nil }
            media?.removeFromSuperlayer()
        }
        originalMediaLayer = nil
        compressedMediaLayer = nil
    }

    func detach() {
        removeMediaLayers()
        controller?.canvas = nil
    }

    func setDivider(_ value: CGFloat) {
        let clamped = min(max(value, 0), 1)
        guard abs(clamped - divider) > 0.0005 else { return }
        divider = clamped
        applyLayout()
    }

    private static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumbnail
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Per-pixel absolute difference amplified ×32 so compression changes that
    /// are invisible at fit scale become legible.
    private static func differenceImage(original: CGImage, compressed: CGImage) -> CGImage? {
        let width = original.width
        let height = original.height
        guard width > 0, height > 0, width == compressed.width, height == compressed.height,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = width * 4
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        var first = [UInt8](repeating: 0, count: height * bytesPerRow)
        var second = [UInt8](repeating: 0, count: height * bytesPerRow)
        let drew: Bool = first.withUnsafeMutableBytes { firstRaw in
            second.withUnsafeMutableBytes { secondRaw in
                guard let firstContext = CGContext(
                    data: firstRaw.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo
                ),
                let secondContext = CGContext(
                    data: secondRaw.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo
                ) else { return false }
                let rect = CGRect(x: 0, y: 0, width: width, height: height)
                firstContext.interpolationQuality = .none
                secondContext.interpolationQuality = .none
                firstContext.draw(original, in: rect)
                secondContext.draw(compressed, in: rect)
                return true
            }
        }
        guard drew else { return nil }
        let count = height * bytesPerRow
        var output = [UInt8](repeating: 255, count: count)
        for pixel in 0..<(width * height) {
            let index = pixel * 4
            output[index] = UInt8(min(255, abs(Int(first[index]) - Int(second[index])) * 32))
            output[index + 1] = UInt8(min(255, abs(Int(first[index + 1]) - Int(second[index + 1])) * 32))
            output[index + 2] = UInt8(min(255, abs(Int(first[index + 2]) - Int(second[index + 2])) * 32))
            output[index + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(output) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytesPerRow, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    private func applyLayout() {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = self.bounds
        let split = min(max(divider, 0), 1) * bounds.width
        root.bounds = bounds
        originalContainer.frame = bounds
        compressedContainer.frame = bounds
        originalMask.frame = CGRect(x: 0, y: 0, width: split, height: bounds.height)
        compressedMask.frame = CGRect(x: split, y: 0, width: max(0, bounds.width - split), height: bounds.height)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let centered = CGPoint(x: bounds.midX + pan.x, y: bounds.midY + pan.y)
        let mediaLayers: [CALayer] = [originalMediaLayer, compressedMediaLayer, differenceLayer].compactMap { $0 }
        for media in mediaLayers {
            media.bounds = CGRect(origin: .zero, size: bounds.size)
            media.position = centered
            media.transform = CATransform3DMakeScale(zoom, zoom, 1)
            media.contentsScale = scale
        }
        CATransaction.commit()
    }

    // MARK: Zoom and pan

    private var mediaAspect: CGFloat {
        if let input, input.pixelWidth > 0, input.pixelHeight > 0 {
            return CGFloat(input.pixelWidth) / CGFloat(input.pixelHeight)
        }
        guard bounds.width > 0, bounds.height > 0 else { return 3 / 2 }
        return bounds.width / bounds.height
    }

    private func fitSize() -> CGSize {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let aspect = mediaAspect
        let boundsAspect = bounds.width / bounds.height
        if aspect >= boundsAspect {
            return CGSize(width: bounds.width, height: bounds.width / aspect)
        }
        return CGSize(width: bounds.height * aspect, height: bounds.height)
    }

    private var actualZoom: CGFloat {
        guard let input, input.pixelWidth > 0, input.pixelHeight > 0, bounds.width > 0 else { return 2 }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let fit = fitSize()
        let nativePointsWidth = CGFloat(input.pixelWidth) / scale
        return max(1, nativePointsWidth / max(1, fit.width))
    }

    private func clampPan() {
        let fit = fitSize()
        let drawnWidth = fit.width * zoom
        let drawnHeight = fit.height * zoom
        let maxX = max(0, (drawnWidth - bounds.width) / 2)
        let maxY = max(0, (drawnHeight - bounds.height) / 2)
        pan.x = min(maxX, max(-maxX, pan.x))
        pan.y = min(maxY, max(-maxY, pan.y))
    }

    func resetZoom() {
        zoom = 1
        pan = .zero
        applyLayout()
    }

    func zoom(by factor: CGFloat, around point: CGPoint?) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let anchor = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let old = zoom
        let next = min(maximumZoom, max(minimumZoom, old * factor))
        guard abs(next - old) > 0.001 else { return }
        let fit = fitSize()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let oldOrigin = CGPoint(
            x: center.x - fit.width * old / 2 + pan.x,
            y: center.y - fit.height * old / 2 + pan.y
        )
        let local = CGPoint(
            x: (anchor.x - oldOrigin.x) / old,
            y: (anchor.y - oldOrigin.y) / old
        )
        let newOrigin = CGPoint(
            x: anchor.x - local.x * next,
            y: anchor.y - local.y * next
        )
        pan = CGPoint(
            x: newOrigin.x - center.x + fit.width * next / 2,
            y: newOrigin.y - center.y + fit.height * next / 2
        )
        zoom = next
        clampPan()
        applyLayout()
    }

    private func toggleZoom(at point: CGPoint) {
        if zoom > minimumZoom * 1.05 {
            resetZoom()
        } else {
            let target = min(maximumZoom, max(2, actualZoom))
            zoom(by: target / zoom, around: point)
        }
    }

    func zoomToActualSize() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let target = min(maximumZoom, max(minimumZoom, actualZoom))
        guard target > minimumZoom * 1.01 else {
            resetZoom()
            return
        }
        zoom(by: target / zoom, around: nil)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoom(at: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let factor = max(0.5, min(1.5, 1 + event.scrollingDeltaY * 0.01))
            zoom(by: factor, around: convert(event.locationInWindow, from: nil))
        } else if zoom > minimumZoom * 1.01 {
            pan.x -= event.scrollingDeltaX
            pan.y -= event.scrollingDeltaY
            clampPan()
            applyLayout()
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            toggleZoom(at: convert(event.locationInWindow, from: nil))
            return
        }
        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDragPoint, zoom > minimumZoom * 1.01 else { return }
        let current = convert(event.locationInWindow, from: nil)
        pan.x += current.x - last.x
        pan.y += current.y - last.y
        lastDragPoint = current
        clampPan()
        applyLayout()
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
    }
}

struct ComparisonCanvasRepresentable: NSViewRepresentable {
    let input: ComparisonInput
    @ObservedObject var controller: ComparisonController

    func makeNSView(context: Context) -> ComparisonCanvasView {
        let view = ComparisonCanvasView()
        view.configure(input: input, controller: controller)
        return view
    }

    func updateNSView(_ nsView: ComparisonCanvasView, context: Context) {
        nsView.configure(input: input, controller: controller)
        nsView.setDivider(controller.divider)
        nsView.refreshPhotoMode()
    }

    static func dismantleNSView(_ nsView: ComparisonCanvasView, coordinator: ()) {
        nsView.detach()
    }
}

// MARK: - Comparison view

/// Reusable before/after comparison: drag the centre handle to wipe between
/// the original (left) and compressed copy (right). Pinch, ⌥/⌘-scroll,
/// double-click and drag zoom/pan; videos autoplay in sync with a play button
/// and scrubber.
struct BeforeAfterComparison: View {
    let item: PreparedItem
    @ObservedObject var controller: ComparisonController

    var body: some View {
        let input = ComparisonInput(item: item)
        let savedPercent = DisplayFormat.savedFraction(source: item.sourceBytes, result: item.copyBytes)
        ZStack {
            ComparisonCanvasRepresentable(input: input, controller: controller)
            CompareChrome(controller: controller, kind: input.kind, savedPercent: savedPercent)
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .onAppear { controller.configure(input) }
        .onChange(of: item.id) { _ in
            controller.configure(ComparisonInput(item: item))
        }
        .accessibilityElement(children: .contain)
    }
}

/// Verified facts and real savings for a prepared copy, shared by the batch
/// preview screen and the main-window preview stage.
struct PreparedFactsStrip: View {
    let item: PreparedItem

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.green)
            Text(Self.verificationLine(item))
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(Self.savingsLine(item))
                .font(.callout.weight(.medium).monospacedDigit())
        }
        .padding(.horizontal, 4)
    }

    static func verificationLine(_ item: PreparedItem) -> String {
        let facts = item.copyFacts ?? item.originalFacts
        let width = facts?.pixelWidth ?? item.asset.pixelWidth
        let height = facts?.pixelHeight ?? item.asset.pixelHeight
        var parts = [localized("Verified")]
        if let trimRange = item.trimRange {
            parts.append(localized("Trimmed to %@", DisplayFormat.duration(trimRange.duration)))
        }
        parts.append("\(width) × \(height)")
        if item.asset.kind == .video {
            let duration = facts?.duration ?? item.asset.duration
            if duration > 0 { parts.append(DisplayFormat.duration(duration)) }
            if facts?.hasAudio == true { parts.append(localized("audio kept")) }
        }
        return parts.joined(separator: " · ")
    }

    static func savingsLine(_ item: PreparedItem) -> String {
        let saved = DisplayFormat.bytes(item.savedBytes)
        if let percent = DisplayFormat.savedFraction(source: item.sourceBytes, result: item.copyBytes) {
            return localized("Saves %@ · %d%% smaller", saved, percent)
        }
        return localized("Saves %@", saved)
    }
}

private struct CompareChrome: View {
    @ObservedObject var controller: ComparisonController
    let kind: MediaKind
    let savedPercent: Int?

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height = max(1, geometry.size.height)
            let x = min(max(controller.divider, 0), 1) * width
            let showingDifference = kind == .photo && controller.showsDifference
            ZStack {
                VStack {
                    HStack(alignment: .top) {
                        if showingDifference {
                            label("\(localized("Difference")) ×32")
                        } else {
                            label(localized("Original"))
                            Spacer()
                            label(savedPercent.map {
                                localized("Compressed · %d%% smaller", $0)
                            } ?? localized("Compressed"))
                        }
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                    Spacer()
                    HStack(alignment: .bottom, spacing: 8) {
                        if kind == .video {
                            videoControls
                        }
                        Spacer(minLength: 8)
                        if kind == .photo {
                            differenceControl
                        }
                        zoomControls
                    }
                    .padding(12)
                }

                if !showingDifference {
                    dividerHandle(width: width, height: height, x: x)
                }
            }
            .coordinateSpace(name: "compare")
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .nativeGlassPill()
    }

    private func dividerHandle(width: CGFloat, height: CGFloat, x: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.9))
                .frame(width: 2)
                .shadow(color: .black.opacity(0.35), radius: 2)
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 36, height: 36)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.72))
            }
        }
        .frame(width: 34, height: height)
        .contentShape(Rectangle())
        .position(x: x, y: height / 2)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("compare"))
                .onChanged { value in
                    controller.divider = min(max(value.location.x / width, 0), 1)
                }
        )
        .help(localized("Drag to compare"))
        .accessibilityLabel(localized("Comparison position"))
        .accessibilityValue("\(Int((controller.divider * 100).rounded()))%")
    }

    private var videoControls: some View {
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

    private var differenceControl: some View {
        HStack(spacing: 2) {
            Button {
                controller.showsDifference.toggle()
            } label: {
                Label(localized("Difference"), systemImage: "square.on.square")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(controller.showsDifference ? Color.accentColor : Color.primary)
            .help(localized("Show pixel differences ×32"))
            .accessibilityLabel(localized("Difference"))
        }
        .nativeGlassPill()
        .allowsHitTesting(true)
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button { controller.zoomOut() } label: {
                Image(systemName: "minus.magnifyingglass")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .help(localized("Zoom out"))
            .accessibilityLabel(localized("Zoom out"))
            Button { controller.resetZoom() } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .help(localized("Fit to window"))
            .accessibilityLabel(localized("Fit to window"))
            Button { controller.zoomToActualSize() } label: {
                Text("100%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .frame(height: 28)
                    .padding(.horizontal, 3)
                    .contentShape(Rectangle())
            }
            .help(localized("Show at actual size"))
            .accessibilityLabel(localized("Show at actual size"))
            Button { controller.zoomIn() } label: {
                Image(systemName: "plus.magnifyingglass")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .help(localized("Zoom in"))
            .accessibilityLabel(localized("Zoom in"))
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.primary)
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .nativeGlassPill()
        .allowsHitTesting(true)
    }
}
