import AppKit
import SwiftUI

/// macOS 13 keyboard bridge (`.onKeyPress` needs macOS 14).
///
/// An `NSView` in the responder chain plus a window-scoped local key monitor:
/// the monitor makes the shortcuts work even when a bottom-bar control holds
/// first responder, and it only claims events for its own window.
///
/// The bridge reports raw key roles; the review screens map them to the flow:
/// K keeps, C compresses, R marks Replace, Left/Right/Up/Down move focus,
/// Space toggles playback in the comparison window and Esc closes it.
struct KeyDownBridge: NSViewRepresentable {
    var onSpace: (() -> Void)? = nil
    var onLeft: (() -> Void)? = nil
    var onRight: (() -> Void)? = nil
    var onUp: (() -> Void)? = nil
    var onDown: (() -> Void)? = nil
    var onReturn: (() -> Void)? = nil
    var onEscape: (() -> Void)? = nil
    var onKeep: (() -> Void)? = nil
    var onCompress: (() -> Void)? = nil
    var onReplace: (() -> Void)? = nil
    var onCommandDelete: (() -> Void)? = nil

    func makeNSView(context: Context) -> KeyCatcher {
        let view = KeyCatcher()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: KeyCatcher, context: Context) {
        apply(to: view)
    }

    static func dismantleNSView(_ nsView: KeyCatcher, coordinator: ()) {
        nsView.tearDown()
    }

    private func apply(to view: KeyCatcher) {
        view.onSpace = onSpace
        view.onLeft = onLeft
        view.onRight = onRight
        view.onUp = onUp
        view.onDown = onDown
        view.onReturn = onReturn
        view.onEscape = onEscape
        view.onKeep = onKeep
        view.onCompress = onCompress
        view.onReplace = onReplace
        view.onCommandDelete = onCommandDelete
        view.updateMonitorsIfNeeded()
    }

    final class KeyCatcher: NSView {
        var onSpace: (() -> Void)?
        var onLeft: (() -> Void)?
        var onRight: (() -> Void)?
        var onUp: (() -> Void)?
        var onDown: (() -> Void)?
        var onReturn: (() -> Void)?
        var onEscape: (() -> Void)?
        var onKeep: (() -> Void)?
        var onCompress: (() -> Void)?
        var onReplace: (() -> Void)?
        var onCommandDelete: (() -> Void)?

        private var monitor: Any?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
                tearDown()
                return
            }
            installMonitorIfNeeded()
            // Sheets become key only after presentation; capturing on this
            // run-loop turn (not construction) is what makes Esc/arrows work
            // without a click.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.window?.makeFirstResponder(self)
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        func tearDown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        func updateMonitorsIfNeeded() {
            guard window != nil else { return }
            installMonitorIfNeeded()
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                return self.handle(event) ? nil : event
            }
        }

        override func keyDown(with event: NSEvent) {
            if handle(event) { return }
            super.keyDown(with: event)
        }

        /// Returns true when the key was consumed by this bridge.
        private func handle(_ event: NSEvent) -> Bool {
            // Cmd+Delete commits, from either the main keyboard's delete key
            // (Backspace, keyCode 51) or forward delete (Fn+Delete, 117).
            let commandFlags = event.modifierFlags
                .intersection([.command, .option, .control, .shift])
            if commandFlags == .command, event.keyCode == 51 || event.keyCode == 117 {
                onCommandDelete?()
                return true
            }
            // Leave system shortcuts (Cmd/Option/Control combinations) alone.
            let hasSystemModifier = !event.modifierFlags
                .intersection([.command, .option, .control]).isEmpty
            guard !hasSystemModifier else { return false }

            // Space and Esc arrive as characters, not SpecialKeys on AppKit.
            if event.charactersIgnoringModifiers == " " {
                onSpace?()
                return true
            }
            if event.charactersIgnoringModifiers == "\u{1B}" {
                onEscape?()
                return true
            }
            // Return and keypad Enter arrive as "\r"/"\n"; handle them by
            // characters so both keyboards trigger the mark action.
            if event.charactersIgnoringModifiers == "\r"
                || event.charactersIgnoringModifiers == "\n" {
                onReturn?()
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k":
                onKeep?()
                return true
            case "c":
                onCompress?()
                return true
            case "r":
                onReplace?()
                return true
            default:
                break
            }
            switch event.specialKey {
            case .leftArrow:
                onLeft?()
            case .rightArrow:
                onRight?()
            case .upArrow:
                onUp?()
            case .downArrow:
                onDown?()
            case .carriageReturn, .newline:
                onReturn?()
            default:
                return false
            }
            return true
        }
    }
}
