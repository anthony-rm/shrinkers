import AppKit
import ShrinkersCore
import SwiftUI

struct CompressingView: View {
    @ObservedObject var model: ShrinkersFlow

    var body: some View {
        let run = model.run
        VStack(spacing: 16) {
            Text(headline(run))
                .font(.title2.weight(.semibold))
            if let run {
                ProgressView(value: Double(run.completed), total: Double(max(1, run.total)))
                    .frame(maxWidth: 520)
                if let current = run.current {
                    Text(DisplayFormat.mediaTitle(for: current))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if run.completed < run.total {
                    Text("Preparing the next item…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !run.results.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(run.results) { result in
                                RunResultRow(result: result, compact: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 340)
                    .padding(.top, 4)
                }
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 32)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Spacer()
                Button(model.isStopping ? localized("Stopping…") : localized("Stop after current item")) {
                    model.stopQueue()
                }
                .nativeButton()
                .controlSize(.large)
                .disabled(model.isStopping)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 16)
            .padding(.top, 4)
        }
    }

    private func headline(_ run: RunProgress?) -> String {
        guard let run else { return localized("Compressing…") }
        if run.completed >= run.total { return localized("Finishing up…") }
        return localized("Compressing %d of %d", min(run.completed + 1, run.total), run.total)
    }
}

struct RunResultRow: View {
    let result: ItemRunResult
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: result.isReplaced ? "checkmark.circle.fill" : "minus.circle")
                .font(.system(size: 15))
                .foregroundStyle(result.isReplaced ? Color.green : Color.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayFormat.mediaTitle(for: result.asset))
                    .font(.body)
                if let reason = result.keptReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(compact ? 1 : 3)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                if let copyBytes = result.copyBytes {
                    Text("\(DisplayFormat.bytes(result.sourceBytes)) → \(DisplayFormat.bytes(copyBytes))")
                        .font(.callout.monospacedDigit())
                    Text(localized("Saved %@", DisplayFormat.bytes(result.savedBytes)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(localized("Kept"))
                        .font(.callout)
                    Text(DisplayFormat.bytes(result.sourceBytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(result.isReplaced ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .accessibilityElement(children: .combine)
    }
}

struct SummaryView: View {
    @ObservedObject var model: ShrinkersFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let summary = model.run?.summary
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero(summary)
                if let summary, !summary.results.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(summary.results) { result in
                            RunResultRow(result: result)
                        }
                    }
                    .padding(18)
                    .nativeGlassCard(cornerRadius: 14)
                }
                if let warning = summary?.historyWarnings.first {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let message = model.undoMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 22)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(summary?.stoppedEarly == true ? localized("Stopped early") : localized("Compression complete"))
        .navigationSubtitle(countLine(replaced: summary?.replacedCount ?? 0, kept: summary?.keptCount ?? 0))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar(summary)
        }
    }

    private func hero(_ summary: RunSummary?) -> some View {
        let replaced = summary?.replacedCount ?? 0
        let kept = summary?.keptCount ?? 0
        let note: String
        if replaced > 0 {
            note = model.sourceIsFolder
                ? localized("Originals moved to the Trash.")
                : localized("Originals are in Recently Deleted, recoverable for 30 days.")
        } else if kept > 0 {
            note = localized("Every original was kept.")
        } else {
            note = localized("Nothing was processed.")
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text("Space freed")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(DisplayFormat.bytes(summary?.savedBytes ?? 0))
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .nativeNumericTextTransition()
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: summary?.savedBytes)
            Text(note)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeGlassCard(cornerRadius: 16)
    }

    private func bottomBar(_ summary: RunSummary?) -> some View {
        let showsOpenPhotos = !DemoMode.isActive && !model.sourceIsFolder && (summary?.replacedCount ?? 0) > 0
        let showsUndo = model.canUndoLastReplacement
        return HStack(spacing: 10) {
            if showsOpenPhotos || showsUndo {
                HStack(spacing: 10) {
                    if showsOpenPhotos {
                        Button {
                            openPhotos()
                        } label: {
                            Label(localized("Open Photos"), systemImage: "photo.on.rectangle")
                        }
                        .nativeBarButton()
                    }
                    if showsOpenPhotos && showsUndo {
                        Divider().frame(height: 20)
                    }
                    if showsUndo {
                        Button {
                            Task { await model.undoLastReplacement() }
                        } label: {
                            Label(localized("Undo Last Replacement"), systemImage: "arrow.uturn.backward")
                        }
                        .nativeBarButton()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .nativeGlassBar(cornerRadius: 22)
            }
            Button {
                Task { await model.rescan() }
            } label: {
                Label(localized("Scan again"), systemImage: "arrow.clockwise")
            }
            .nativeProminentButton()
            .controlSize(.large)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }

    private func countLine(replaced: Int, kept: Int) -> String {
        if replaced == 0, kept == 0 { return localized("No items processed") }
        if kept == 0 {
            return replaced == 1 ? localized("1 item replaced") : localized("%d items replaced", replaced)
        }
        if replaced == 0 {
            return kept == 1 ? localized("1 item kept") : localized("%d items kept", kept)
        }
        return localized("%d replaced · %d kept", replaced, kept)
    }

    private func openPhotos() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") else {
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct EditedDisclosureView: View {
    @ObservedObject var model: ShrinkersFlow

    var body: some View {
        let count = model.editedDisclosureItemCount
        let focused = model.editedDisclosureIsFocusedReplacement
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.orange)
            Text(focused
                ? localized("This item has edits")
                : (count == 1 ? localized("1 selected item has edits") : localized("%d selected items have edits", count)))
                .font(.headline)
            Text("Replacing an edited item removes its unedited original and Photos' revert ability. The copy keeps the edited look.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 12) {
                Button("Cancel") {
                    model.cancelEditedDisclosure()
                }
                .nativeButton()
                .keyboardShortcut(.cancelAction)
                Button(focused ? localized("Replace Original") : localized("Replace Edited Items")) {
                    Task { await model.confirmEditedDisclosureAndStart() }
                }
                .nativeProminentButton()
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 420)
    }
}

struct HistoryView: View {
    @ObservedObject var model: ShrinkersFlow

    var body: some View {
        let totals = model.historyTotals
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("History")
                        .font(.title2.weight(.semibold))
                    Text(HistoryView.countLine(
                        replaced: totals.replacedCount,
                        kept: totals.keptCount,
                        undone: totals.undoneCount,
                        deleted: totals.deletedCount
                    ))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { model.dismissHistory() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
            }
            if totals.replacedCount > 0 || totals.deletedCount > 0 {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Space freed")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(DisplayFormat.bytes(totals.spaceFreedBytes))
                        .font(.system(size: 36, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
            if let error = model.historyLoadError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let message = model.undoMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.historyEntries.isEmpty {
                Text("Nothing compressed yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(model.historyEntries.reversed())) { entry in
                            HistoryRow(
                                entry: entry,
                                isUndone: model.undoneRecordIDs.contains(entry.id),
                                canUndo: model.canUndo(entry),
                                isUndoing: model.undoingRecordID == entry.id,
                                onUndo: { Task { await model.undo(entry: entry) } }
                            )
                        }
                    }
                }
                .frame(minHeight: 260, maxHeight: 420)
            }
        }
        .padding(28)
        .frame(width: 680)
    }

    static func countLine(replaced: Int, kept: Int, undone: Int, deleted: Int = 0) -> String {
        var parts: [String] = []
        if replaced == 1 { parts.append(localized("1 replaced")) } else if replaced > 0 { parts.append(localized("%d replaced", replaced)) }
        if deleted == 1 { parts.append(localized("1 deleted")) } else if deleted > 0 { parts.append(localized("%d deleted", deleted)) }
        if kept == 1 { parts.append(localized("1 kept")) } else if kept > 0 { parts.append(localized("%d kept", kept)) }
        if undone == 1 { parts.append(localized("1 undone")) } else if undone > 0 { parts.append(localized("%d undone", undone)) }
        return parts.isEmpty ? localized("No entries") : parts.joined(separator: " · ")
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry
    let isUndone: Bool
    let canUndo: Bool
    let isUndoing: Bool
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbolName)
                .font(.system(size: 15))
                .foregroundStyle(highlight ? Color.accentColor : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayFormat.mediaTitle(
                    kind: entry.kind,
                    pixelWidth: entry.pixelWidth,
                    pixelHeight: entry.pixelHeight,
                    duration: entry.duration
                ))
                .font(.body)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                switch entry.outcome {
                case .replaced:
                    Text("\(DisplayFormat.bytes(entry.sourceBytes)) → \(DisplayFormat.bytes(entry.resultBytes))")
                        .font(.callout.monospacedDigit())
                    if isUndone {
                        Text(localized("Undone"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(localized("Saved %@", DisplayFormat.bytes(entry.savedBytes)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if canUndo {
                            Button(isUndoing ? localized("Undoing…") : localized("Undo")) { onUndo() }
                                .nativeButton()
                                .controlSize(.small)
                                .disabled(isUndoing)
                                .help(localized("Replaced items can be undone while their backup is kept: 30 days, up to 5 GB."))
                        }
                    }
                case .kept:
                    Text(localized("Kept"))
                        .font(.callout)
                    Text(DisplayFormat.bytes(entry.sourceBytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                case .undone:
                    Text(localized("Restored"))
                        .font(.callout)
                    Text(localized("Undone"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                case .deleted:
                    Text(localized("Deleted"))
                        .font(.callout)
                    Text(DisplayFormat.bytes(entry.sourceBytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .nativeGlassCard(cornerRadius: 10)
        .accessibilityElement(children: .combine)
    }

    private var highlight: Bool {
        entry.outcome == .replaced && !isUndone
    }

    private var subtitle: String {
        let when = DisplayFormat.dateTime(entry.completedAt)
        if let reason = entry.reason, entry.outcome != .replaced { return "\(when) · \(reason)" }
        return when
    }

    private var symbolName: String {
        switch entry.outcome {
        case .undone: return "arrow.uturn.backward.circle"
        case .deleted: return "trash"
        case .replaced, .kept:
            switch entry.kind {
            case MediaKind.video.rawValue: return "video"
            case MediaKind.livePhoto.rawValue: return "livephoto"
            default: return "photo"
            }
        }
    }
}
