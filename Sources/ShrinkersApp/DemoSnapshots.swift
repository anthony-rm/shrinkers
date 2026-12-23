import AppKit
import ShrinkersCore
import SwiftUI
import UniformTypeIdentifiers

/// `--demo-snapshot <dir>`: renders the demo screens to PNGs with SwiftUI's
/// ImageRenderer, so README screenshots and visual checks work without an
/// unlocked display and without touching Photos.
@MainActor
enum DemoSnapshots {
    static func run(model: ShrinkersFlow) async {
        guard let directory = DemoMode.snapshotDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var waited = 0
        while model.phase != .report && waited < 120 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        guard model.phase == .report else {
            NSApp.terminate(nil)
            return
        }

        let onboardingAdapter = DemoLibraryAdapter(
            store: DemoStore(assets: []), status: .notDetermined
        )
        let onboardingFlow = ShrinkersFlow(access: onboardingAdapter, loader: onboardingAdapter)
        await onboardingFlow.resumeIfPossible()
        // Show the real first-launch actions (Photos + folder) even in demo
        // snapshot mode.
        let wasDemoActive = DemoMode.isActive
        DemoMode.isActive = false
        render(OnboardingView(model: onboardingFlow), size: CGSize(width: 1100, height: 860),
               name: "onboarding", in: directory)
        DemoMode.isActive = wasDemoActive
        render(ScanningView(model: onboardingFlow), size: CGSize(width: 1100, height: 860),
               name: "scanning", in: directory)

        let window = CGSize(width: 1100, height: 860)
        // The offscreen renderer cannot draw AVPlayer, so the report snapshot
        // focuses a photo and shows the real main-window preview stage.
        if let photo = model.report?.assets.first(where: { !$0.isVideo }) {
            model.focus(on: photo)
        }
        render(ReportView(model: model), size: window, name: "report", in: directory)

        // Trim the shortest demo video and capture the focused stage with the
        // verified trimmed copy, then discard the copy without replacing.
        if let video = model.report?.assets.first(where: {
            $0.kind == .video && !$0.hasAdjustments && $0.localIdentifier == "demo-video-6"
        }) {
            model.focus(on: video)
            await model.prepareTrimmedFocusedPreview(range: TrimRange(start: 1, duration: 2))
            if let preview = model.focusedPreview, let source = await DemoMode.previewFile(for: video) {
                render(ReportView(model: model), size: window, name: "trim-preview", in: directory)
                render(
                    VideoTrimSheet(
                        asset: video, source: .url(source), model: model,
                        onCancel: {}, onTrim: { _ in }
                    ),
                    size: CGSize(width: 600, height: 500), name: "trim-sheet", in: directory
                )
                print("trim snapshot: prepared \(preview.copyBytes) bytes, range \(String(describing: preview.trimRange))")
            }
            model.keepFocusedPreview()
        }

        // Explicit threshold for this scripted demo so the edited demo video
        // is selected and the queue stops on the disclosure sheet instead.
        model.threshold = SelectionRules.defaultThreshold
        await model.startQueue()
        if model.editedDisclosurePresented {
            render(EditedDisclosureView(model: model), size: CGSize(width: 460, height: 300),
                   name: "disclosure", in: directory)
            model.cancelEditedDisclosure()
        }

        model.showHistory()
        render(HistoryView(model: model), size: CGSize(width: 680, height: 620),
               name: "history", in: directory)
        model.dismissHistory()

        // Keep edited items out of the snapshot queue, then prepare copies
        // and capture the preparation screen and the side-by-side preview.
        for asset in model.report?.assets ?? [] where asset.hasAdjustments {
            model.setDecision(.keep, for: asset)
        }
        let prepareTask = Task { await model.startQueue() }
        var spins = 0
        while model.phase != .compressing && spins < 200 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            spins += 1
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
        render(CompressingView(model: model), size: window, name: "compressing", in: directory)
        await prepareTask.value
        if model.phase == .preview {
            render(PreviewView(model: model), size: window, name: "preview", in: directory)
            await model.approveAllRemainingPreviews()
        }
        render(SummaryView(model: model), size: window, name: "summary", in: directory)

        model.showHistory()
        render(HistoryView(model: model), size: CGSize(width: 680, height: 620),
               name: "history-after", in: directory)
        model.dismissHistory()

        if model.canUndoLastReplacement {
            await model.undoLastReplacement()
            model.showHistory()
            render(HistoryView(model: model), size: CGSize(width: 680, height: 620),
                   name: "history-undone", in: directory)
            model.dismissHistory()
        }

        NSApp.terminate(nil)
    }

    private static func render<V: View>(_ view: V, size: CGSize, name: String, in directory: URL) {
        let content = view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else {
            print("snapshot \(name): renderer returned no image")
            return
        }
        let url = directory.appendingPathComponent("\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}
