import AppKit
import ShrinkersCore
import SwiftUI

/// Progress for the commit run. Each marked item is replaced fail-closed on
/// its own; Stop after current item leaves the rest marked for a later commit.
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
                    model.stopCommit()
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
        guard let run else { return localized("Replacing…") }
        if run.completed >= run.total { return localized("Finishing up…") }
        return localized("Replacing %d of %d", min(run.completed + 1, run.total), run.total)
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
            RoundedRectangle(cornerRadius: GlassCorners.inset, style: .continuous)
                .fill(result.isReplaced ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .accessibilityElement(children: .combine)
    }
}

/// One disclosure summary just before a commit that includes edited items.
struct EditedDisclosureView: View {
    @ObservedObject var model: ShrinkersFlow

    var body: some View {
        let items = model.editedDisclosureItems
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.orange)
            Text(items.count == 1
                 ? localized("1 item marked Replace has edits")
                 : localized("%d items marked Replace have edits", items.count))
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { asset in
                        HStack(spacing: 8) {
                            Image(systemName: asset.kind.symbolName)
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(DisplayFormat.mediaTitle(for: asset))
                                .font(.callout)
                            Spacer(minLength: 8)
                            Text(DisplayFormat.bytes(asset.knownByteSize ?? 0))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 160)
            .nativeGlassCard(cornerRadius: GlassCorners.inset)
            Text("Replacing an edited item removes its unedited original and Photos' revert ability. The copy keeps the edited look.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 12) {
                Button(localized("Cancel")) {
                    model.cancelEditedDisclosure()
                }
                .nativeButton()
                .keyboardShortcut(.cancelAction)
                Button(items.count == 1
                       ? localized("Replace 1 item")
                       : localized("Replace %d items", items.count)) {
                    Task { await model.confirmEditedDisclosureAndCommit() }
                }
                .nativeProminentButton()
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 460)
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
        .nativeGlassCard(cornerRadius: GlassCorners.inset)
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
