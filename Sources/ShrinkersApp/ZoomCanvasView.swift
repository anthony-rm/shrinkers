import AppKit

/// NSImage-backed zoom canvas with pinch, scroll and double-click zoom; the
/// single-item preview in the stage (the comparison has its own paired canvas).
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
