import ShrinkersCore
import SwiftUI

/// Presentation state for the trim sheet in the main-window stage.
final class TrimStageState: ObservableObject {
    @Published var sheetPresented = false
    @Published var source: VideoPreviewSource?
}

/// The two handle positions while choosing a range; 0...1 of the timeline.
final class TrimSelection: ObservableObject {
    @Published var startFraction: Double = 0
    @Published var endFraction: Double = 1
}

private enum TrimEdge {
    case start
    case end
}

/// Pick a shorter range of a regular video. The chosen range is encoded into
/// a verified copy next; the original stays untouched until Replace Original.
struct VideoTrimSheet: View {
    let asset: AssetSnapshot
    let source: VideoPreviewSource
    @ObservedObject var model: ShrinkersFlow
    let onCancel: () -> Void
    let onTrim: (TrimRange) -> Void

    @StateObject private var selection = TrimSelection()
    @StateObject private var previewController = VideoPreviewController()

    private var totalDuration: TimeInterval { max(0, asset.duration) }

    /// While a handle moves, the preview pauses on the boundary frame:
    /// the first kept frame for the start handle, the last kept frame for the
    /// end handle.
    private func showFrame(at fraction: Double, edge: TrimEdge) {
        previewController.pause()
        let timeline = previewController.duration > 0 ? previewController.duration : totalDuration
        guard timeline > 0 else { return }
        let seconds = fraction * timeline
        let boundary = edge == .start
            ? seconds
            : max(selection.startFraction * timeline, seconds - 0.04)
        previewController.seek(to: min(max(0, boundary), max(timeline - 0.01, 0)))
    }

    private var resolvedRange: TrimRange? {
        TrimRange(
            start: totalDuration * selection.startFraction,
            duration: totalDuration * (selection.endFraction - selection.startFraction)
        ).resolved(forTotalDuration: totalDuration)
    }

    private var estimate: Int64? {
        guard let resolvedRange else { return nil }
        return SavingsEstimator.projectedByteSize(
            for: asset, preset: model.preset, overrides: model.encodingOverrides,
            trimRange: resolvedRange
        )
    }

    private var minimumSpan: Double {
        guard totalDuration > 0 else { return 1 }
        return min(1, max(0.001, TrimRange.minimumDuration / totalDuration))
    }

    private var summaryLine: String {
        guard let resolvedRange, let estimate else {
            return localized("Drag a handle to choose a shorter section.")
        }
        return localized(
            "Selected %@ of %@ · ~%@",
            DisplayFormat.duration(resolvedRange.duration),
            DisplayFormat.duration(totalDuration),
            DisplayFormat.bytes(estimate)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localized("Trim video"))
                .font(.title3.weight(.semibold))

            ZStack {
                RoundedRectangle(cornerRadius: GlassCorners.media).fill(Color.black.opacity(0.82))
                VideoPreviewPlayer(
                    source: source,
                    identity: "trim|\(asset.localIdentifier)",
                    autoPlay: false,
                    externalController: previewController
                )
                .clipShape(RoundedRectangle(cornerRadius: GlassCorners.media))
            }
            .frame(height: 250)

            TrimRangeBar(
                start: $selection.startFraction,
                end: $selection.endFraction,
                minimumSpan: minimumSpan,
                onScrub: showFrame
            )

            HStack {
                Text(DisplayFormat.duration(totalDuration * selection.startFraction))
                Spacer()
                Text(DisplayFormat.duration(totalDuration * selection.endFraction))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            Text(summaryLine)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Spacer()
                Button(localized("Cancel")) { onCancel() }
                    .nativeButton()
                Button(localized("Trim & Compress")) {
                    if let resolvedRange { onTrim(resolvedRange) }
                }
                .nativeProminentButton()
                .disabled(resolvedRange == nil)
                .help(localized("Drag a handle to choose a shorter section."))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 600)
        .onExitCommand { onCancel() }
    }
}

private struct TrimRangeBar: View {
    @Binding var start: Double
    @Binding var end: Double
    let minimumSpan: Double
    let onScrub: (Double, TrimEdge) -> Void

    private let handleWidth: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let usable = max(1, width - handleWidth)
            let startX = handleWidth / 2 + usable * CGFloat(start)
            let endX = handleWidth / 2 + usable * CGFloat(end)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 6)
                    .padding(.horizontal, handleWidth / 2)
                Capsule()
                    .fill(Color.accentColor.opacity(0.85))
                    .frame(width: max(0, endX - startX), height: 6)
                    .offset(x: startX)
                TrimBarHandle(x: startX, handleWidth: handleWidth, usable: usable) { fraction in
                    let next = min(max(fraction, 0), end - minimumSpan)
                    start = next
                    onScrub(next, .start)
                }
                TrimBarHandle(x: endX, handleWidth: handleWidth, usable: usable) { fraction in
                    let next = min(max(fraction, start + minimumSpan), 1)
                    end = next
                    onScrub(next, .end)
                }
            }
            .frame(height: 30)
            .coordinateSpace(name: "trimBar")
        }
        .frame(height: 30)
    }
}

private struct TrimBarHandle: View {
    let x: CGFloat
    let handleWidth: CGFloat
    let usable: CGFloat
    let onMove: (Double) -> Void

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color.accentColor)
            .frame(width: handleWidth, height: 26)
            .overlay(
                Capsule()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 3, height: 10)
            )
            .position(x: x, y: 15)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("trimBar"))
                    .onChanged { value in
                        let fraction = Double((value.location.x - handleWidth / 2) / usable)
                        onMove(fraction)
                    }
            )
    }
}
