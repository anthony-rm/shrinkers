import ShrinkersCore
import SwiftUI

struct ReportView: View {
    @ObservedObject var model: ShrinkersFlow

    var body: some View {
        let report = model.report ?? ScanReport(assets: [])
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if let notice = model.photosReplacementBlockedReason {
                    InlineNotice(text: notice)
                }
                SavingsPanel(model: model, report: report)
                if report.assetCount > 0 {
                    BreakdownPanel(model: model, report: report)
                    GeometryReader { geometry in
                        let listWidth = min(max(geometry.size.width * 0.28, 320), 420)
                        HStack(alignment: .top, spacing: 14) {
                            ReviewColumn(model: model, report: report)
                                .frame(width: listWidth)
                            if let focused = model.focusedAsset {
                                AssetPreviewStage(model: model, asset: focused)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ReportBar(model: model)
        }
        .navigationTitle("Scan report")
        .navigationSubtitle(reportSubtitle(report))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("Preset", selection: $model.preset) {
                    ForEach(Preset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .font(.callout.weight(.medium))
                .nativeProminentControlSize()
                .help(PresetCopy.detail(preset: model.preset, overrides: model.encodingOverrides))
                .accessibilityLabel("Preset")

                Picker("Photos", selection: $model.photoFormat) {
                    Text("Photos: HEIC").tag(PhotoOutputFormat.heic)
                    Text("Photos: JPEG").tag(PhotoOutputFormat.jpeg)
                    Text("Photos: Original format").tag(PhotoOutputFormat.matchOriginal)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Photo output format")

                Button {
                    model.settingsPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .help("Compression Settings…")
                .accessibilityLabel("Compression settings")
            }
        }
        .sheet(isPresented: Binding(
            get: { model.editedDisclosurePresented },
            set: { if !$0 { model.cancelEditedDisclosure() } }
        )) {
            EditedDisclosureView(model: model)
        }
    }

    private func reportSubtitle(_ report: ScanReport) -> String {
        model.sourceName.map { "\($0) · \(Self.librarySummary(report))" }
            ?? Self.librarySummary(report)
    }

    static func librarySummary(_ report: ScanReport) -> String {
        if report.assetCount == 0 { return localized("No photos or videos") }
        if report.sizedCount == 0 {
            return report.assetCount == 1
                ? localized("1 item · sizes unavailable")
                : localized("%d items · sizes unavailable", report.assetCount)
        }
        if report.unknownSizeCount > 0 {
            return report.assetCount == 1
                ? localized("1 item · %@ measured · %d unknown size", DisplayFormat.bytes(report.totalBytes), report.unknownSizeCount)
                : localized("%d items · %@ measured · %d unknown size", report.assetCount, DisplayFormat.bytes(report.totalBytes), report.unknownSizeCount)
        }
        return report.assetCount == 1
            ? localized("1 item · %@", DisplayFormat.bytes(report.totalBytes))
            : localized("%d items · %@", report.assetCount, DisplayFormat.bytes(report.totalBytes))
    }
}

struct SavingsPanel: View {
    @ObservedObject var model: ShrinkersFlow
    let report: ScanReport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let estimate = report.estimate(for: model.preset, overrides: model.encodingOverrides)
        let hasSizes = report.sizedCount > 0
        let savings = estimate.estimatedSavingsBytes
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Estimated savings")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if !model.encodingOverrides.isDefault {
                            Badge(text: localized("Custom"))
                        }
                    }
                    Text(hasSizes && savings > 0 ? DisplayFormat.estimated(savings) : "—")
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .nativeNumericTextTransition()
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: savings)
                }
                Spacer()
                if hasSizes, estimate.shrinkableCount > 0 {
                    Text(estimate.shrinkableCount == 1
                         ? localized("1 item could shrink")
                         : localized("%d items could shrink", estimate.shrinkableCount))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            let note = Self.note(report: report, estimate: estimate)
            if !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeGlassCard(cornerRadius: 16)
        .accessibilityElement(children: .combine)
    }

    private static func note(report: ScanReport, estimate: PresetEstimate) -> String {
        if report.assetCount == 0 { return localized("Nothing to measure.") }
        if report.sizedCount == 0 { return localized("Photos didn't report file sizes for these items.") }
        if estimate.estimatedSavingsBytes == 0 {
            return localized("An estimate. Nothing is expected to shrink with this preset.")
        }
        return ""
    }
}

struct BreakdownPanel: View {
    @ObservedObject var model: ShrinkersFlow
    let report: ScanReport

    var body: some View {
        let estimate = report.estimate(for: model.preset, overrides: model.encodingOverrides)
        let kinds = MediaKind.allCases.filter { report.totals(for: $0).count > 0 }
        HStack(spacing: 10) {
            ForEach(kinds, id: \.self) { kind in
                KindCard(
                    kind: kind,
                    total: report.totals(for: kind),
                    savings: estimate.savings(for: kind),
                    selectionState: model.selectionState(for: kind),
                    onToggle: { model.toggleSelection(of: kind) }
                )
            }
        }
    }
}

struct KindCard: View {
    let kind: MediaKind
    let total: KindTotal
    let savings: Int64
    let selectionState: KindSelectionState
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 10) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 15))
                    .foregroundStyle(.tint)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(kind.title)
                            .font(.callout.weight(.medium))
                        Text(total.count == 1 ? localized("1 item") : localized("%d items", total.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        if total.bytes > 0 {
                            Text(DisplayFormat.bytes(total.bytes))
                                .font(.caption.monospacedDigit())
                        }
                        Text(savingsLine)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if selectionState != .unavailable {
                    Image(systemName: selectionSymbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selectionState == .all ? Color.accentColor : Color.secondary)
                        .frame(width: 20)
                        .nativeSymbolReplaceTransition()
                        .animation(.easeInOut(duration: 0.16), value: selectionState)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nativeGlassCard(cornerRadius: 12, interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selectionState == .unavailable)
        .help(selectionState == .unavailable ? "" : localized("Select or deselect all items of this kind"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(selectionState == .unavailable ? "" : localized("Select or deselect all items of this kind"))
    }

    private var selectionSymbol: String {
        switch selectionState {
        case .all: return "checkmark.square.fill"
        case .partial: return "minus.square.fill"
        case .none: return "square"
        case .unavailable: return "square"
        }
    }

    private var savingsLine: String {
        if kind == .livePhoto { return localized("Preview to choose") }
        if total.bytes == 0 { return localized("Sizes unknown") }
        if savings > 0 { return localized("%@ smaller", DisplayFormat.estimated(savings)) }
        return localized("No estimated gain")
    }
}

struct ReviewColumn: View {
    @ObservedObject var model: ShrinkersFlow
    let report: ScanReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(localized("All")) { model.selectAll() }
                    .help(localized("Select all items that can be compressed"))
                Button(localized("None")) { model.deselectAll() }
                    .help(localized("Deselect all items"))
                Button(localized("Invert")) { model.invertSelection() }
                    .help(localized("Invert selection"))
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .controlSize(.regular)
            .font(.callout.weight(.medium))
            .disabled(report.assets.isEmpty)
            Text(localized("Largest items"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 1)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(Array(report.assets.enumerated()), id: \.element.id) { index, asset in
                        ItemRow(
                            asset: asset,
                            preset: model.preset,
                            overrides: model.encodingOverrides,
                            isSelected: model.isSelected(asset),
                            isSelectable: model.isSelectable(asset),
                            isFocused: model.focusedAsset?.localIdentifier == asset.localIdentifier,
                            isFolder: model.sourceIsFolder,
                            isDemo: DemoMode.isActive,
                            onFocus: { model.focus(on: asset) },
                            onToggle: { model.toggleDecision(for: asset) },
                            onDelete: { model.requestDeletion(of: asset) }
                        )
                        if index < report.assets.count - 1 {
                            Divider()
                                .padding(.leading, 64)
                                .padding(.trailing, 6)
                                .opacity(0.55)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .nativeGlassCard(cornerRadius: 14)
    }
}

@MainActor
final class RowHoverState: ObservableObject {
    @Published var isHovering = false
}

struct ItemRow: View {
    let asset: AssetSnapshot
    let preset: Preset
    let overrides: EncodingOverrides
    let isSelected: Bool
    let isSelectable: Bool
    let isFocused: Bool
    let isFolder: Bool
    let isDemo: Bool
    let onFocus: () -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    @StateObject private var hover = RowHoverState()

    var body: some View {
        rowBody
            .onHover { hover.isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hover.isHovering)
            .contextMenu {
                Button(localized("Delete…")) { onDelete() }
            }
    }

    private var rowBody: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(
                get: { isSelected },
                set: { newValue in if newValue != isSelected { onToggle() } }
            )) {
                EmptyView()
            }
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.regular)
            .disabled(!isSelectable)
            .help(selectionLabel)
            .accessibilityLabel(selectionLabel)
            .frame(width: 22)

            Button(action: onFocus) {
                HStack(spacing: 8) {
                    AssetThumbnailView(
                        asset: asset, isFolder: isFolder, isDemo: isDemo, size: 42
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(DisplayFormat.mediaTitle(for: asset))
                            .font(.callout)
                            .lineLimit(1)
                        if let date = asset.creationDate {
                            Text(DisplayFormat.date(date))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(sizeLine)
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                        Text(DisplayFormat.projectedLine(for: asset, preset: preset, overrides: overrides))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(DisplayFormat.mediaTitle(for: asset)), \(sizeLine), \(DisplayFormat.projectedLine(for: asset, preset: preset, overrides: overrides))")
            .accessibilityHint(localized("Preview this item"))
        }
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(rowStroke, lineWidth: 1)
        )
    }

    private var rowFill: Color {
        if isFocused { return Color.primary.opacity(hover.isHovering ? 0.10 : 0.07) }
        if hover.isHovering { return Color.primary.opacity(0.055) }
        if isSelected { return Color.accentColor.opacity(0.055) }
        return .clear
    }

    private var rowStroke: Color {
        if isFocused { return Color.primary.opacity(0.14) }
        if hover.isHovering { return Color.primary.opacity(0.08) }
        return .clear
    }

    private var selectionLabel: String {
        if !isSelectable { return localized("Skipped") }
        return isSelected ? localized("Selected for compression") : localized("Kept")
    }

    private var sizeLine: String {
        guard let size = asset.knownByteSize else { return localized("Unknown size") }
        return DisplayFormat.bytes(size)
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .nativeGlassPill()
    }
}

/// A quiet, full-width warning for a feature this Mac cannot run.
struct InlineNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeGlassCard(cornerRadius: 10)
    }
}

struct ReportBar: View {
    @ObservedObject var model: ShrinkersFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let count = model.selectedItems.count
        let savings = model.selectedEstimatedSavings
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(Self.selectionSummary(count: count, savings: savings))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.leading, 4)
                    .nativeNumericTextTransition()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: count)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: savings)
                Divider().frame(height: 20)
                Button {
                    model.requestDeletionOfSelected()
                } label: {
                    Label(localized("Delete…"), systemImage: "trash")
                }
                .nativeBarButton()
                .disabled(count == 0 || model.isDeleting)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: 22)
            Button {
                Task { await model.startQueue() }
            } label: {
                Label(Self.compressTitle(count: count), systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .nativeProminentButton()
            .controlSize(.large)
            .disabled(count == 0 || model.photosReplacementBlockedReason != nil)
            .help(model.photosReplacementBlockedReason ?? localized("Compress the selected items into verified copies"))
        }
        .padding(.horizontal, 27)
        .padding(.bottom, 13)
        .padding(.top, 4)
    }

    static func selectionSummary(count: Int, savings: Int64) -> String {
        guard count > 0 else { return localized("Nothing selected") }
        guard savings > 0 else {
            return count == 1 ? localized("1 item") : localized("%d items", count)
        }
        let estimated = DisplayFormat.estimated(savings)
        return count == 1
            ? localized("1 item · %@ estimated", estimated)
            : localized("%d items · %@ estimated", count, estimated)
    }

    static func compressTitle(count: Int) -> String {
        if count <= 0 { return localized("Compress") }
        return count == 1 ? localized("Compress 1 item") : localized("Compress %d items", count)
    }
}

extension Preset {
    var title: String {
        switch self {
        case .keep4K: return localized("High quality")
        case .balanced: return localized("Balanced")
        case .max: return localized("Smallest files")
        }
    }
}

extension MediaKind {
    var title: String {
        switch self {
        case .video: return localized("Videos")
        case .photo: return localized("Photos")
        case .livePhoto: return localized("Live Photos")
        }
    }

    var symbolName: String {
        switch self {
        case .video: return "video"
        case .photo: return "photo"
        case .livePhoto: return "livephoto"
        }
    }
}
