import AppKit
import ShrinkersCore
import SwiftUI

/// Reports the NSWindow hosting a view so the full-screen presentation can
/// drive that window.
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

/// Puts the main window itself into real macOS full screen for the comparison
/// and brings it back afterwards. Leaving full screen any other way (system
/// gesture, green button, ⌃⌘F) closes the presentation too.
@MainActor
final class FullScreenComparisonController: ObservableObject {
    private weak var window: NSWindow?
    private weak var model: ShrinkersFlow?
    private var exitObserver: NSObjectProtocol?
    private var enterObserver: NSObjectProtocol?

    func attach(window: NSWindow) {
        guard self.window !== window else { return }
        if let exitObserver { NotificationCenter.default.removeObserver(exitObserver) }
        if let enterObserver { NotificationCenter.default.removeObserver(enterObserver) }
        self.window = window
        exitObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let model = self.model, model.fullScreenPresented else { return }
                model.closeFullScreenComparison()
            }
        }
        enterObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.window === window else { return }
                // The presentation closed while the window was still entering
                // full screen: bring it back out.
                if self.model?.fullScreenPresented != true {
                    window.toggleFullScreen(nil)
                }
            }
        }
    }

    func sync(presented: Bool, model: ShrinkersFlow) {
        self.model = model
        guard let window else { return }
        if presented {
            // A SwiftUI window arrives with full-screen disallowed; full
            // screen needs the primary behavior and no fullScreenNone.
            window.collectionBehavior.remove(.fullScreenNone)
            window.collectionBehavior.insert(.fullScreenPrimary)
            if #available(macOS 14.0, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            window.makeKeyAndOrderFront(nil)
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        } else if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }
}

/// The comparison on the whole display: the main window in real full screen
/// with the comparison filling it and the review controls floating over it.
/// Esc or Close leaves full screen.
struct FullScreenComparisonView: View {
    @ObservedObject var model: ShrinkersFlow
    @StateObject private var controller = ComparisonController()

    private var focused: AssetSnapshot? { model.focusedAsset }
    private var prepared: PreparedItem? { model.focusedPreview }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            media
                .ignoresSafeArea()
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) { bottomBar }
        .preferredColorScheme(.dark)
        .background(
            KeyDownBridge(
                onSpace: { controller.togglePlayback() },
                onLeft: { model.focusPrevious() },
                onRight: { model.focusNext() },
                onUp: { model.focusPrevious() },
                onDown: { model.focusNext() },
                onEscape: { model.closeFullScreenComparison() },
                onKeep: { model.keepFocused() },
                onCompress: { Task { await model.compressFocused() } },
                onReplace: { model.markFocusedForReplacement() }
            )
            .frame(width: 0, height: 0)
        )
        .onChange(of: prepared?.id) { _ in
            if prepared == nil { controller.teardown() }
        }
        .onDisappear { controller.teardown() }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var media: some View {
        if let item = prepared {
            if item.trimRange != nil {
                VideoPreviewPlayer(
                    source: .url(item.copyURL),
                    identity: "trimmed|\(item.id)|\(item.copyBytes)",
                    autoPlay: true
                )
            } else {
                ComparisonView(
                    item: item, style: model.comparisonStyle, fillsScreen: true, controller: controller
                )
            }
        } else if model.isCompressingFocused {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(model.focusedCompressionLabel)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.8))
            }
        } else {
            VStack(spacing: 14) {
                if let failure = model.focusedPreviewFailure {
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.7))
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
                    if model.isPendingVerification(focused) { Badge(text: localized("To verify")) }
                    Divider().frame(height: 20)
                }
                Button(localized("Close")) { model.closeFullScreenComparison() }
                    .nativeBarButton()
                    .help(localized("Exit Full Screen (Esc)"))
                    .accessibilityLabel(localized("Close"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: GlassCorners.bar)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity)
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
                    .disabled(model.isCompressingFocused
                              || (focused.map { model.isKept($0) || model.isReplaceMarked($0) } ?? true))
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
            .nativeGlassBar(cornerRadius: GlassCorners.bar)
            if model.fastMode {
                Button {
                    model.closeFullScreenComparison()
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
                        systemImage: focused.map { model.isReplaceMarked($0) } == true
                            ? "checkmark"
                            : "arrow.down.right.and.arrow.up.left"
                    )
                }
                .nativeProminentButton()
                .controlSize(.large)
                .disabled(!model.canReplaceFocused || (focused.map { model.isReplaceMarked($0) } ?? true))
                .help(model.photosReplacementBlockedReason ?? localized("Mark this copy to replace the original (R)"))
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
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
