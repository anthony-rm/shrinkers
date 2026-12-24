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
        // focuses a photo and shows the real main-window stage.
        if let photo = model.report?.assets.first(where: { !$0.isVideo }) {
            model.focus(on: photo)
        }
        render(ReportView(model: model), size: window, name: "report", in: directory)

        // Compress the focused photo: the stage swaps to the side-by-side
        // comparison; capture the stage and the comparison window content.
        await model.compressFocused()
        if let preview = model.focusedPreview {
            render(ReportView(model: model), size: window, name: "comparison", in: directory)
            render(ComparisonWindowView(model: model), size: window, name: "comparison-window", in: directory)
            print("comparison snapshot: staged \(preview.copyBytes) bytes")
            model.keepFocused()
        }

        // Trim the shortest demo video and capture the focused stage with the
        // trimmed copy, then discard it without keeping the item.
        if let video = model.report?.assets.first(where: {
            $0.kind == .video && !$0.hasAdjustments && $0.localIdentifier == "demo-video-6"
        }) {
            model.focus(on: video)
            await model.trimFocused(range: TrimRange(start: 1, duration: 2))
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
            model.focus(on: model.report?.assets.first(where: { !$0.hasAdjustments && $0.kind == .photo }) ?? video)
        }

        // Edited items: compress and mark the edited demo video, then stop on
        // the disclosure summary sheet before the commit run.
        if let edited = model.report?.assets.first(where: { $0.hasAdjustments && $0.kind == .video }) {
            model.focus(on: edited)
            await model.compressFocused()
            model.markFocusedForReplacement()
            await model.requestCommit()
            if model.editedDisclosurePresented {
                render(EditedDisclosureView(model: model), size: CGSize(width: 500, height: 360),
                       name: "disclosure", in: directory)
                await model.confirmEditedDisclosureAndCommit()
            }
        }

        model.showHistory()
        render(HistoryView(model: model), size: CGSize(width: 680, height: 620),
               name: "history", in: directory)
        model.dismissHistory()

        // Mark two more items Replace, commit them, and capture the progress
        // screen plus the report afterwards (snapshot popup included).
        var marked = 0
        for asset in model.report?.assets ?? [] {
            guard marked < 2, !asset.hasAdjustments, model.isWalkMember(asset),
                  !model.isKept(asset), !model.isReplaceMarked(asset) else { continue }
            model.focus(on: asset)
            await model.compressFocused()
            model.markFocusedForReplacement()
            marked += 1
        }
        let commitTask = Task { await model.requestCommit() }
        var spins = 0
        while model.phase != .compressing && spins < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            spins += 1
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
        render(CompressingView(model: model), size: window, name: "compressing", in: directory)
        await commitTask.value
        render(ReportView(model: model), size: window, name: "report-after-commit", in: directory)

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
