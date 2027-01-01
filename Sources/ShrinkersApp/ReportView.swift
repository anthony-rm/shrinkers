import ShrinkersCore
import SwiftUI

struct ReportView: View {
    @ObservedObject var model: ShrinkersFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let report = model.report ?? ScanReport(assets: [])
        GeometryReader { geometry in
            let listWidth = min(max(geometry.size.width * 0.28, 320), 420)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    if let notice = model.photosReplacementBlockedReason {
                        InlineNotice(text: notice)
                    }
                    SavingsPanel(model: model, report: report)
                    if report.assetCount > 0 {
                        BreakdownPanel(model: model, report: report)
                        ReviewColumn(model: model, report: report)
                            .frame(maxHeight: .infinity)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .frame(width: listWidth)
                if let focused = model.focusedAsset {
                    AssetPreviewStage(model: model, asset: focused)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .overlay(alignment: .center) { commitNotice }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ReportBar(model: model)
        }
        .background {
            // The full-screen comparison brings its own bridge; keeping this
            // one active would fire every shortcut twice.
            if !model.fullScreenPresented {
                KeyDownBridge(
                    onLeft: { model.focusPrevious() },
                    onRight: { model.focusNext() },
                    onUp: { model.focusPrevious() },
                    onDown: { model.focusNext() },
                    onKeep: { model.keepFocused() },
                    onCompress: { Task { await model.compressFocused() } },
                    onReplace: { model.markFocusedForReplacement() }
                )
                .frame(width: 0, height: 0)
            }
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

    @ViewBuilder
    private var commitNotice: some View {
        if let summary = model.lastCommit {
            Text(CommitCopy.notice(summary))
                .font(.callout.weight(.medium).monospacedDigit())
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .nativeGlassPill()
                .allowsHitTesting(false)
                .task(id: summary) {
                    try? await Task.sleep(nanoseconds: 3_500_000_000)
                    if model.lastCommit == summary { model.dismissCommitNotice() }
                }
                .transition(.opacity)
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
        let estimate = model.estimate ?? PresetEstimate()
        let hasSizes = report.sizedCount > 0
        let savings = estimate.estimatedSavingsBytes
        VStack(alignment: .leading, spacing: 5) {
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
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .allowsTightening(true)
                    .nativeNumericTextTransition()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: savings)
                if hasSizes, estimate.shrinkableCount > 0 {
                    Text(estimate.shrinkableCount == 1
                         ? localized("1 item could shrink")
                         : localized("%d items could shrink", estimate.shrinkableCount))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.8)
                }
            }
            let note = Self.note(report: report, estimate: estimate, allKept: model.isEverythingKept)
            if !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeGlassCard(cornerRadius: GlassCorners.card)
        .accessibilityElement(children: .combine)
    }

    private static func note(report: ScanReport, estimate: PresetEstimate, allKept: Bool) -> String {
        if report.assetCount == 0 { return localized("Nothing to measure.") }
        if report.sizedCount == 0 { return localized("Photos didn't report file sizes for these items.") }
        if estimate.estimatedSavingsBytes == 0 {
            if allKept { return localized("All items are kept.") }
            return localized("An estimate. Nothing is expected to shrink with this preset.")
        }
        return ""
    }
}

/// Kind chips: each card narrows the walk to that media kind. Stacked at the
/// list width so a label never wraps into a narrow column.
struct BreakdownPanel: View {
    @ObservedObject var model: ShrinkersFlow
    let report: ScanReport

    var body: some View {
        let estimate = model.estimate ?? PresetEstimate()
        let kinds = MediaKind.allCases.filter { model.totals(for: $0).count > 0 }
        VStack(spacing: 8) {
            ForEach(kinds, id: \.self) { kind in
                KindCard(
                    kind: kind,
                    total: model.totals(for: kind),
                    savings: estimate.savings(for: kind),
                    isFilterActive: model.kindFilter == kind,
                    onToggle: { model.toggleKindFilter(kind) }
                )
            }
        }
    }
}

struct KindCard: View {
    let kind: MediaKind
    let total: KindTotal
    let savings: Int64
    let isFilterActive: Bool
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
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: isFilterActive ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isFilterActive ? Color.accentColor : Color.secondary)
                    .frame(width: 20)
                    .nativeSymbolReplaceTransition()
                    .animation(.easeInOut(duration: 0.16), value: isFilterActive)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nativeGlassCard(cornerRadius: GlassCorners.card, interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(localized("Show only this kind"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(localized("Show only this kind"))
    }

    private var savingsLine: String {
        if kind == .livePhoto { return localized("Convert or compress") }
        if total.bytes == 0 { return localized("Sizes unknown") }
        if savings > 0 { return localized("%@ smaller", DisplayFormat.estimated(savings)) }
        return localized("No estimated gain")
    }
}

struct ReviewColumn: View {
    @ObservedObject var model: ShrinkersFlow
    let report: ScanReport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let assets = model.listedAssets
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(localized("Largest items"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Toggle(localized("Show kept"), isOn: $model.showsKept)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
            }
            .padding(.bottom, 1)
            if assets.isEmpty {
                Text(emptyLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                                ItemRow(
                                    asset: asset,
                                    preset: model.preset,
                                    overrides: model.encodingOverrides,
                                    isFocused: model.focusedAsset?.localIdentifier == asset.localIdentifier,
                                    isKept: model.isKept(asset),
                                    isReplaceMarked: model.isReplaceMarked(asset),
                                    isCompressing: model.isCompressing(asset),
                                    isPendingVerification: model.isPendingVerification(asset),
                                    failureReason: model.failureReason(for: asset),
                                    isFolder: model.sourceIsFolder,
                                    isDemo: DemoMode.isActive,
                                    onFocus: { model.focus(on: asset) },
                                    onUnkeep: { model.unkeep(asset) },
                                    onDelete: { model.requestDeletion(of: asset) }
                                )
                                if index < assets.count - 1 {
                                    Divider()
                                        .padding(.leading, 58)
                                        .padding(.trailing, 6)
                                        .opacity(0.55)
                                }
                            }
                        }
                    }
                    .onAppear { scrollToFocused(proxy, animated: false) }
                    .onChange(of: model.focusedIdentifier) { _ in
                        scrollToFocused(proxy, animated: true)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .nativeGlassCard(cornerRadius: GlassCorners.card)
    }

    /// Keyboard navigation moves focus in the flow; the list follows so the
    /// focused row stays in view.
    private func scrollToFocused(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = model.focusedIdentifier else { return }
        if animated {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                proxy.scrollTo(id, anchor: .center)
            }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    private var emptyLine: String {
        if model.walkAssets.isEmpty { return localized("Nothing is expected to shrink with this setting.") }
        if !model.showsKept && model.keptIdentifiers.isEmpty == false { return localized("All items are kept.") }
        return localized("No items of this kind.")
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
    let isFocused: Bool
    let isKept: Bool
    let isReplaceMarked: Bool
    let isCompressing: Bool
    let isPendingVerification: Bool
    let failureReason: String?
    let isFolder: Bool
    let isDemo: Bool
    let onFocus: () -> Void
    let onUnkeep: () -> Void
    let onDelete: () -> Void
    @StateObject private var hover = RowHoverState()

    var body: some View {
        rowBody
            .onHover { hover.isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hover.isHovering)
            .contextMenu {
                if isKept {
                    Button(localized("Un-keep")) { onUnkeep() }
                }
                Button(localized("Delete…")) { onDelete() }
            }
    }

    private var rowBody: some View {
        HStack(spacing: 6) {
            Button(action: onFocus) {
                HStack(spacing: 8) {
                    AssetThumbnailView(
                        asset: asset, isFolder: isFolder, isDemo: isDemo, size: 42
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(DisplayFormat.mediaTitle(for: asset))
                            .font(.callout)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            if let date = asset.creationDate {
                                Text(DisplayFormat.date(date))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if isKept {
                                Text(localized("Kept"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            } else if isReplaceMarked {
                                Text(localized("Replace"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.tint)
                            } else if failureReason != nil {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .help(failureReason ?? "")
                            } else if isCompressing {
                                Text(localized("Compressing…"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            } else if isPendingVerification {
                                Text(localized("To verify"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(sizeLine)
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                        if !isKept {
                            Text(DisplayFormat.projectedLine(for: asset, preset: preset, overrides: overrides))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(DisplayFormat.mediaTitle(for: asset)), \(sizeLine), \(stateLine)")
            .accessibilityHint(localized("Show this item"))
            if isKept {
                Button(action: onUnkeep) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption.weight(.medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .nativeIconButton()
                .controlSize(.small)
                .help(localized("Un-keep"))
                .accessibilityLabel(localized("Un-keep"))
            }
        }
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: GlassCorners.row, style: .continuous)
                .fill(rowFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GlassCorners.row, style: .continuous)
                .stroke(rowStroke, lineWidth: 1)
        )
    }

    private var stateLine: String {
        if isKept { return localized("Kept") }
        if isReplaceMarked { return localized("Replace") }
        if isCompressing { return localized("Compressing…") }
        if isPendingVerification { return localized("To verify") }
        return DisplayFormat.projectedLine(for: asset, preset: preset, overrides: overrides)
    }

    private var rowFill: Color {
        if isFocused { return Color.primary.opacity(hover.isHovering ? 0.10 : 0.07) }
        if hover.isHovering { return Color.primary.opacity(0.055) }
        return .clear
    }

    private var rowStroke: Color {
        if isFocused { return Color.primary.opacity(0.14) }
        if hover.isHovering { return Color.primary.opacity(0.08) }
        return .clear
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
        .nativeGlassCard(cornerRadius: GlassCorners.inset)
    }
}

struct ReportBar: View {
    @ObservedObject var model: ShrinkersFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let count = model.markedReplacementCount
        let savings = model.markedReplacementSavedBytes
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(positionLine)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.leading, 4)
                    .nativeNumericTextTransition()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: model.focusedIdentifier)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: count)
                Divider().frame(height: 20)
                if model.fastMode {
                    Button(localized("Compress all")) {
                        model.compressAll()
                    }
                    .nativeBarButton()
                    .disabled(!model.canCompressAll)
                    .help(localized("Compress all remaining items"))
                }
                Button {
                    if let asset = model.focusedAsset { model.requestDeletion(of: asset) }
                } label: {
                    Label(localized("Delete…"), systemImage: "trash")
                }
                .nativeBarButton()
                .disabled(model.focusedAsset == nil || model.isDeleting || model.isCompressingAny)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .nativeGlassBar(cornerRadius: GlassCorners.bar)
            if model.isCompressingAny {
                Button(localized("Stop")) {
                    model.stopAllCompressions()
                }
                .nativeProminentButton()
                .controlSize(.large)
                .help(localized("Stop compressing everything"))
            } else {
                Button {
                    Task { await model.requestCommit() }
                } label: {
                    Label(Self.commitTitle(count: count, savings: savings), systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .nativeProminentButton()
                .controlSize(.large)
                .disabled(!model.canCommitReplacements)
                .help(model.photosReplacementBlockedReason
                      ?? localized("Replace the marked originals with their compressed copies"))
            }
        }
        .padding(.horizontal, 27)
        .padding(.bottom, 13)
        .padding(.top, 4)
    }

    private var positionLine: String {
        let walk = model.walkAssets
        guard !walk.isEmpty, let focused = model.focusedAsset,
              let index = walk.firstIndex(where: { $0.localIdentifier == focused.localIdentifier }) else {
            return localized("Item —")
        }
        return localized("Item %d of %d", index + 1, walk.count)
    }

    static func commitTitle(count: Int, savings: Int64) -> String {
        guard count > 0 else { return localized("Replace") }
        let freed = DisplayFormat.bytes(savings)
        return count == 1
            ? localized("Replace 1 original · free %@", freed)
            : localized("Replace %d originals · free %@", count, freed)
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
