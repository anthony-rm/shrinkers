import AppKit
import ShrinkersCore
import SwiftUI

/// Reports the NSWindow hosting a view so the comparison window can track and
/// close with the main window.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window { onWindow(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window { onWindow(window) }
        }
    }
}

/// Owns the separate comparison window (macOS 13: no `dismissWindow`). It
/// shares the flow with the main window: navigation there moves focus in the
/// main window, closing the main window closes it, and closing it returns to
/// the main window on the same item.
@MainActor
final class ComparisonWindowController: NSObject, ObservableObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var mainWindow: NSWindow?
    private weak var model: ShrinkersFlow?
    private var mainCloseObserver: NSObjectProtocol?

    func attach(mainWindow: NSWindow) {
        guard self.mainWindow !== mainWindow else { return }
        if let mainCloseObserver { NotificationCenter.default.removeObserver(mainCloseObserver) }
        self.mainWindow = mainWindow
        mainCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: mainWindow, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.close(returningToMain: false) }
        }
    }

    func sync(isPresented: Bool, model: ShrinkersFlow) {
        self.model = model
        if isPresented {
            show(model: model)
        } else if window != nil {
            close(returningToMain: false)
        }
    }

    private func show(model: ShrinkersFlow) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = localized("Compare")
        window.minSize = NSSize(width: 760, height: 480)
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: ComparisonWindowView(model: model))
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    private func close(returningToMain: Bool) {
        guard let window else { return }
        self.window = nil
        window.delegate = nil
        window.close()
        if let model, model.comparisonWindowOpen {
            model.closeComparisonWindow()
        }
        if returningToMain, let mainWindow {
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        if let model, model.comparisonWindowOpen {
            model.closeComparisonWindow()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
    }
}

/// The comparison window: the same side-by-side comparison and stage state,
/// with mirrored review controls (Compress, Keep, Replace, next/previous).
struct ComparisonWindowView: View {
    @ObservedObject var model: ShrinkersFlow
    @StateObject private var controller = ComparisonController()

    private var focused: AssetSnapshot? { model.focusedAsset }
    private var prepared: PreparedItem? { model.focusedPreview }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                content
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBar
            }
        }
        .preferredColorScheme(.dark)
        .background(
            KeyDownBridge(
                onSpace: { controller.togglePlayback() },
                onLeft: { model.focusPrevious() },
                onRight: { model.focusNext() },
                onUp: { model.focusPrevious() },
                onDown: { model.focusNext() },
                onEscape: { model.closeComparisonWindow() },
                onKeep: { model.keepFocused() },
                onCompress: { Task { await model.compressFocused() } },
                onReplace: { model.markFocusedForReplacement() },
                onSwipeLeft: { model.focusNext() },
                onSwipeRight: { model.focusPrevious() }
            )
            .frame(width: 0, height: 0)
        )
        .onChange(of: prepared?.id) { _ in
            if prepared == nil { controller.teardown() }
        }
        .onDisappear { controller.teardown() }
        .accessibilityElement(children: .contain)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if let focused {
                    Text(positionLine)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text(DisplayFormat.mediaTitle(for: focused))
                        .font(.callout.weight(.medium))
                    if focused.hasAdjustments { Badge(text: localized("Edited")) }
                    if focused.isFavorite { Badge(text: localized("Favorite")) }
                    if model.isKept(focused) { Badge(text: localized("Kept")) }
                    if model.isReplaceMarked(focused) { Badge(text: localized("Replace")) }
                    Divider().frame(height: 20)
                }
                Button(localized("Close")) { model.closeComparisonWindow() }
                    .nativeBarButton()
                    .help(localized("Close (Esc)"))
                    .accessibilityLabel(localized("Close"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        if let item = prepared {
            VStack(spacing: 10) {
                if item.trimRange != nil {
                    VideoPreviewPlayer(
                        source: .url(item.copyURL),
                        identity: "trimmed|\(item.id)|\(item.copyBytes)",
                        autoPlay: true
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    SideBySideComparison(item: item, controller: controller)
                }
                PreparedFactsStrip(item: item)
            }
        } else if model.isCompressingFocused {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.large)
                Text(model.focusedCompressionLabel)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 12) {
                if let failure = model.focusedPreviewFailure {
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(localized("Compress")) {
                    Task { await model.compressFocused() }
                }
                .nativeProminentButton()
                .controlSize(.large)
                .disabled(!model.canCompressFocused)
                .help(localized("Compress this item (C)"))
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { model.focusPrevious() } label: {
                    Image(systemName: "chevron.left")
                }
                .nativeBarButton()
                .help(localized("Previous item (←)"))
                .accessibilityLabel(localized("Previous item"))
                Button { model.focusNext() } label: {
                    Image(systemName: "chevron.right")
                }
                .nativeBarButton()
                .help(localized("Next item (→)"))
                .accessibilityLabel(localized("Next item"))
                Divider().frame(height: 20)
                Button(localized("Keep")) { model.keepFocused() }
                    .nativeBarButton()
                    .disabled(model.isCompressingFocused || (focused.map { model.isKept($0) || model.isReplaceMarked($0) } ?? true))
                    .help(localized("Keep the original (K)"))
                Button(localized("Compress")) {
                    Task { await model.compressFocused() }
                }
                .nativeBarButton()
                .disabled(!model.canCompressFocused)
                .help(localized("Compress this item (C)"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
            Button(localized("Replace")) {
                model.markFocusedForReplacement()
            }
            .nativeProminentButton()
            .controlSize(.large)
            .disabled(!model.canReplaceFocused || (focused.map { model.isReplaceMarked($0) } ?? true))
            .help(model.photosReplacementBlockedReason ?? localized("Mark this copy to replace the original (R)"))
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }

    private var positionLine: String {
        let walk = model.walkAssets
        guard let focused, let index = walk.firstIndex(where: { $0.localIdentifier == focused.localIdentifier }) else {
            return ""
        }
        return localized("%d of %d", index + 1, walk.count)
    }
}
