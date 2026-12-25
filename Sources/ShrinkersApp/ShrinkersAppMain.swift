import AppKit
import ShrinkersCore
import ShrinkersEncode
import ShrinkersPhotoKit
import SwiftUI

struct RootView: View {
    @ObservedObject var model: ShrinkersFlow
    @StateObject private var fullScreen = FullScreenComparisonController()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch model.phase {
            case .onboarding:
                OnboardingView(model: model)
                    .transition(phaseTransition)
            case .scanning:
                ScanningView(model: model)
                    .transition(phaseTransition)
            case .report:
                ReportView(model: model)
                    .transition(phaseTransition)
            case .compressing:
                CompressingView(model: model)
                    .transition(phaseTransition)
            }
            if model.fullScreenPresented && model.phase == .report {
                FullScreenComparisonView(model: model)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.9), value: model.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.fullScreenPresented)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.09), Color.clear],
                startPoint: .top, endPoint: .center
            )
            .ignoresSafeArea()
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $model.historyPresented) {
            HistoryView(model: model)
        }
        .sheet(isPresented: $model.settingsPresented) {
            CompressionSettingsView(model: model)
        }
        .alert(
            DeletionCopy.title(for: model.pendingDeletion, isFolder: model.sourceIsFolder),
            isPresented: $model.deletionConfirmationPresented
        ) {
            Button(DeletionCopy.confirmButton(isFolder: model.sourceIsFolder), role: .destructive) {
                Task { await model.confirmDeletion() }
            }
            Button("Cancel", role: .cancel) { model.cancelDeletion() }
        } message: {
            Text(DeletionCopy.message(
                for: model.pendingDeletion,
                isFolder: model.sourceIsFolder,
                totalBytes: model.deletionCandidateBytes
            ))
        }
        .alert(
            localized("Couldn't delete items"),
            isPresented: Binding(
                get: { model.deletionFailureMessage != nil },
                set: { if !$0 { model.dismissDeletionFailure() } }
            )
        ) {
            Button(localized("OK"), role: .cancel) { model.dismissDeletionFailure() }
        } message: {
            Text(model.deletionFailureMessage ?? "")
        }
        .onChange(of: model.phase) { phase in
            if DemoMode.isActive {
                DemoMode.applySceneIfNeeded(phase: phase, model: model)
            }
        }
        .toolbar(model.fullScreenPresented ? .hidden : .automatic, for: .windowToolbar)
        .background(
            WindowReader { window in
                fullScreen.attach(window: window)
            }
            .frame(width: 0, height: 0)
        )
        .onAppear {
            fullScreen.sync(presented: model.fullScreenPresented, model: model)
        }
        .onChange(of: model.fullScreenPresented) { presented in
            fullScreen.sync(presented: presented, model: model)
        }
        .task {
            if DemoMode.snapshotDirectory != nil {
                await DemoSnapshots.run(model: model)
            }
        }
    }

    private var phaseTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.985, anchor: .center)),
                removal: .opacity
            )
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    @ObservedObject var model: ShrinkersFlow

    private static let brand = Color(red: 0.08, green: 0.52, blue: 0.42)

    var body: some View {
        ZStack {
            OnboardingBackdrop()
            // Wait for the access answer before painting controls: a
            // returning launch leaves this screen a beat later, and buttons
            // painted first took the window's initial keyboard focus under
            // Full Keyboard Access — a ring that read as "selected" and then
            // faded out with the departing onboarding.
            if model.hasResolvedAccess {
                VStack(spacing: 0) {
                    Spacer(minLength: 24)
                    if model.authorization == .denied {
                        deniedContent
                    } else {
                        welcomeContent
                    }
                    Spacer(minLength: 24)
                }
                .padding(40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.resumeIfPossible() }
    }

    private var welcomeContent: some View {
        VStack(spacing: 0) {
            appIconView
                .accessibilityHidden(true)
            Text(localized("Shrink large photos and videos."))
                .font(.system(size: 30, weight: .semibold))
                .multilineTextAlignment(.center)
                .padding(.top, 24)
            SampleSavingsCard()
                .padding(.top, 26)
            VStack(spacing: 10) {
                Button {
                    Task { await model.requestAccessThenScan() }
                } label: {
                    Text(localized("Scan my library"))
                        .frame(minWidth: 300)
                }
                .nativeProminentButton(tint: Self.brand)
                .controlSize(.large)
                .nativeActionButtonShape()
                if !DemoMode.isActive || DemoMode.onboardingOnly {
                    Button {
                        chooseFolder()
                    } label: {
                        Text(localized("Open a folder…"))
                            .frame(minWidth: 300)
                    }
                    .nativeButton()
                    .controlSize(.large)
                    .nativeActionButtonShape()
                }
            }
            .padding(.top, 30)

            if let notice = model.photosReplacementBlockedReason {
                InlineNotice(text: notice)
                    .frame(maxWidth: 440)
                    .padding(.top, 16)
            }

            if let failure = model.scanFailureMessage {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .padding(.top, 14)
            }

            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(Self.brand)
                Text(localized("Nothing changes until you replace."))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.top, 18)
        }
        .frame(maxWidth: 620)
    }

    private var deniedContent: some View {
        VStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: GlassCorners.card, style: .continuous)
                    .fill(.clear)
                Image(systemName: "lock.shield")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Self.brand)
            }
            .frame(width: 92, height: 92)
            .nativeGlassCard(cornerRadius: GlassCorners.card)
            .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
            Text(localized("Shrinkers needs access to your photos."))
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Link(destination: URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!) {
                Text(localized("Open System Settings"))
                    .frame(minWidth: 300)
            }
            .nativeProminentButton(tint: Self.brand)
            .controlSize(.large)
        }
        .frame(maxWidth: 520)
    }

    @ViewBuilder private var appIconView: some View {
        if let icon = Self.appIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: Self.brand.opacity(0.32), radius: 20, y: 9)
        } else {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Self.brand)
                .frame(width: 96, height: 96)
        }
    }

    private static var appIcon: NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = localized("Open a Folder")
        panel.message = localized("Choose a folder to scan for large photos and videos.")
        panel.prompt = localized("Scan")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scanner = FolderLibraryScanner(root: url)
        let replacement = FolderReplacementService()
        let services = ReplacementServices(
            exporter: FolderOriginalExporter(),
            compressor: ShrinkersMediaConverter(),
            verifier: MediaVerifier(),
            metadata: replacement,
            photos: replacement,
            history: HistoryLog(),
            stagingRoot: ReplacementServices.defaultStagingRoot(),
            backupStore: UndoBackupStore(),
            undoer: replacement,
            sourceIsFolder: true
        )
        Task {
            await model.switchSource(
                access: scanner,
                loader: scanner,
                services: services,
                sourceName: url.lastPathComponent
            )
        }
    }
}

private struct OnboardingBackdrop: View {
    private static let brand = Color(red: 0.08, green: 0.52, blue: 0.42)

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(
                colors: [Self.brand.opacity(0.16), Self.brand.opacity(0.03), .clear],
                center: UnitPoint(x: 0.5, y: 0.24),
                startRadius: 20,
                endRadius: 600
            )
            RadialGradient(
                colors: [Color.accentColor.opacity(0.09), .clear],
                center: UnitPoint(x: 0.88, y: 0.86),
                startRadius: 10,
                endRadius: 460
            )
        }
        .ignoresSafeArea()
    }
}

struct SampleSavingsCard: View {
    private static let brand = Color(red: 0.08, green: 0.52, blue: 0.42)

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: GlassCorners.media, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Self.brand, Self.brand.opacity(0.72)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "video.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 3) {
                Text(localized("4K video · 1:00"))
                    .font(.callout.weight(.medium))
                HStack(spacing: 7) {
                    Text(localized("480 MB"))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                    Text(localized("~ 54 MB"))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Self.brand)
                }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 6) {
                Text(localized("%d%% smaller", 88))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.brand)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Self.brand.opacity(0.12)))
                Text(localized("Balanced"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .nativeGlassPill()
            }
        }
        .padding(20)
        .frame(maxWidth: 500)
        .nativeGlassCard(cornerRadius: GlassCorners.card)
        .shadow(color: .black.opacity(0.11), radius: 18, y: 8)
        .accessibilityElement(children: .combine)
    }
}

struct ScanningView: View {
    @ObservedObject var model: ShrinkersFlow

    var body: some View {
        let progress = model.scanProgress
        let activity = progress?.activity ?? .opening
        let reused = (progress?.reusedCount ?? 0) > 0
        VStack(spacing: 12) {
            Spacer(minLength: 8)
            Text(title(activity: activity, reused: reused))
                .font(.title2.weight(.semibold))
            progressArea(progress)
                .padding(.top, 6)
                .padding(.bottom, 2)
            if let progress, let line = countAndETALine(progress) {
                Text(line)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func title(activity: ScanActivity, reused: Bool) -> String {
        if model.sourceIsFolder {
            switch activity {
            case .opening: return localized("Opening this folder")
            case .measuring, .updating: return localized("Measuring this folder")
            case .finishing: return localized("Finishing up")
            }
        }
        switch activity {
        case .opening: return reused ? localized("Updating your library") : localized("Opening your library")
        case .measuring: return localized("Measuring your library")
        case .updating: return localized("Updating your library")
        case .finishing: return localized("Finishing up")
        }
    }

    @ViewBuilder private func progressArea(_ progress: ScanProgress?) -> some View {
        if let fraction = progress?.fractionCompleted {
            ProgressView(value: min(max(fraction, 0), 1))
                .frame(width: 380)
        } else {
            ProgressView()
                .controlSize(.large)
        }
    }

    private func countAndETALine(_ progress: ScanProgress) -> String? {
        switch progress.activity {
        case .opening, .finishing:
            return nil
        case .measuring, .updating:
            let completed = progress.completed.formatted()
            let total = progress.total.formatted()
            let changed = progress.activity == .updating
            guard let eta = progress.estimatedRemaining else {
                if progress.completed == 0 {
                    return changed
                        ? localized("%@ of %@ changed items · estimating time remaining…", completed, total)
                        : localized("%@ of %@ items · estimating time remaining…", completed, total)
                }
                return changed
                    ? localized("%@ of %@ changed items", completed, total)
                    : localized("%@ of %@ items", completed, total)
            }
            if eta < 1.5 {
                return changed
                    ? localized("%@ of %@ changed items · almost done", completed, total)
                    : localized("%@ of %@ items · almost done", completed, total)
            }
            let remaining = DisplayFormat.remaining(eta)
            return changed
                ? localized("%@ of %@ changed items · %@ left", completed, total, remaining)
                : localized("%@ of %@ items · %@ left", completed, total, remaining)
        }
    }
}

// MARK: - Entry point

@main
struct ShrinkersDesktopApp: App {
    @StateObject private var model: ShrinkersFlow

    init() {
        DemoMode.configure(from: ProcessInfo.processInfo.arguments)
        if DemoMode.isActive {
            _model = StateObject(wrappedValue: DemoMode.makeDemoFlow())
        } else {
            let adapter = PhotoKitLibraryAdapter()
            let capabilities = MachineCapabilities.current
            let photos = PhotoKitReplacementService(
                nativeMetadataAvailable: capabilities.nativePhotoMetadataAvailable
            )
            let backupStore = UndoBackupStore()
            backupStore.prune()
            let services = ReplacementServices(
                exporter: PhotoKitOriginalExporter(),
                compressor: ShrinkersMediaConverter(),
                verifier: MediaVerifier(),
                metadata: photos,
                photos: photos,
                history: HistoryLog(),
                stagingRoot: ReplacementServices.defaultStagingRoot(),
                backupStore: backupStore,
                undoer: photos
            )
            let flow = ShrinkersFlow(
                access: adapter,
                loader: adapter,
                services: services,
                sessionStore: ReviewSessionStore(),
                settingsStore: CompressionSettingsStore(),
                capabilities: capabilities,
                tokens: adapter,
                scanCache: ScanCacheStore.defaultStore()
            )
            _model = StateObject(wrappedValue: flow)
        }
    }

    private var canReview: Bool {
        model.phase == .report && model.report != nil
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .frame(minWidth: 920, minHeight: 640)
        }
        .defaultSize(width: 1100, height: 860)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Shrinkers") {
                    showLightfastAboutPanel()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Rescan Library") {
                    Task { await model.rescan() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.phase == .onboarding || model.phase == .scanning || model.phase == .compressing)
                Divider()
                Button("History…") {
                    model.showHistory()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model.report == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Last Replacement") {
                    Task { await model.undoLastReplacement() }
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndoLastReplacement)
            }
            CommandGroup(replacing: .pasteboard) {
                Button("Keep") {
                    model.keepFocused()
                }
                .disabled(!canReview)
                Button("Compress") {
                    Task { await model.compressFocused() }
                }
                .disabled(!canReview || !model.canCompressFocused)
                Button("Replace") {
                    model.markFocusedForReplacement()
                }
                .disabled(!canReview || !model.canReplaceFocused)
                Divider()
                Button("Full Screen") {
                    model.toggleFullScreenComparison()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model.phase != .report
                          || (!model.fullScreenPresented && !model.canOpenFullScreenComparison))
                Divider()
                Button("Delete Focused Item…") {
                    if let asset = model.focusedAsset { model.requestDeletion(of: asset) }
                }
                .disabled(!canReview || model.focusedAsset == nil || model.isDeleting)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Compression Settings…") {
                    model.settingsPresented = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Menu("Lightfast") {
                    Button("Keepers on GitHub") {
                        NSWorkspace.shared.open(LightfastLinks.keepers)
                    }
                    Button("Shrinkers on GitHub") {
                        NSWorkspace.shared.open(LightfastLinks.shrinkers)
                    }
                    Button("Lightfast suite on GitHub") {
                        NSWorkspace.shared.open(LightfastLinks.suite)
                    }
                }
            }
        }
    }
}

enum LightfastLinks {
    static let suite = URL(string: "https://github.com/anthony-rm/lightfast")!
    static let keepers = URL(string: "https://github.com/anthony-rm/keepers")!
    static let shrinkers = URL(string: "https://github.com/anthony-rm/shrinkers")!
}

@MainActor func showLightfastAboutPanel() {
    let credits = NSAttributedString(
        string: localized("Part of Lightfast — a small suite of macOS apps for Apple Photos."),
        attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
    )
    NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
}
