# Review redesign — agreed plan

Signed-off plan for reworking the Shrinkers review experience. This supersedes
the review/preview flow described in `v1-implementation-notes.md` ("Preview"
and "Auto-replace" sections); the replacement, verification and undo sequences
there still stand.

## 1. One review surface (main window)

- The scan report stays the main screen: the left column holds the savings
  panel, the breakdown cards and the item list, all at one shared width; the
  stage fills the rest of the window width at full window height.
- There is one way to compress and decide: the stage. Removed:
  - the separate batch Preview screen (`PreviewView`),
  - the per-item "Preview Compressed" path on the report stage,
  - "Keep all / Replace all remaining",
  - "Replace without preview" (auto-replace setting).
  The photo-format picker moves from the toolbar into Settings; the preset
  picker stays in the header.
- No background or prefetch encoding. Encoding runs only when the user
  triggers Compress for the focused item.
- Before Compress the stage shows the original preview plus one "Compress"
  button. On Compress it shows progress (iCloud-only download, if any, then
  encode), and once a verified copy exists the side-by-side comparison takes
  over as the stage content for that item: original left, compressed right,
  50/50, synced zoom/pan for photos, synced playback for videos.
- Full-screen: a button on the stage (and ⇧⌘F) opens a separate comparison
  window, which the user can put in its own full-screen space. It shows the
  same side-by-side comparison and mirrors review controls (Compress, Keep,
  Replace, next/previous). It shares state with the main window: navigating
  there moves focus in the main window; closing the main window closes it;
  closing it returns to the main window on the same item.

## 2. Decisions and shortcuts

- Replace is enabled only once a verified compressed copy exists. Keep is
  available immediately on the original preview, with no encoding.
- K = Keep, C = Compress, R = Replace, arrows move focus. Deciding
  auto-advances to the next undecided item (shown as original + Compress).
  The first shrinkable item is focused when a scan finishes.
- Walk membership: only items estimated to shrink, largest-first. Kind chips
  filter the queue; there is no pre-selection step.
- Variants (trim; Live Photo Convert to Still / Compress Live Photo) live on
  the focused item's stage: choosing one rewrites that item's planned output,
  re-encodes it, and updates the comparison before the user decides. The
  variant persists for that item for the session and clears on a preset change
  or when the scan or source changes.
- Items that cannot shrink (encode failure, copy not smaller, verification
  failure) show the reason, have Replace disabled, and focus auto-skips them.
- Staged copies: items marked Replace keep their copy until commit, so
  revisiting shows the comparison instantly. Keep-marked and undecided items
  release theirs when focus moves, so revisiting an undecided item re-encodes.
- Changing preset or photo format mid-review discards every staged copy and
  clears all Replace marks; Keep marks survive. Revisiting re-encodes under
  the new setting.

## 3. Commit as checkpoint

- Bottom-bar button: "Replace 7 originals · free 4.2 GB". Available at any
  time; undecided items are untouched; it doubles as stop. After one commit
  the user keeps reviewing and can commit again.
- Edited items: one disclosure summary sheet just before the run, listing the
  edited items marked Replace (replacing removes the unedited original and
  Photos' revert). No sheet when none are marked.
- The run uses the existing fail-closed replace per item on the existing
  progress screen with "Stop after current item"; decisions are locked while
  it runs.
- No summary screen (`SummaryView` goes away). After the run:
  - report snapshots become the new copies (sizes and savings update),
  - committed items leave the pending count,
  - focus moves to the next undecided item,
  - a small text-only popup says "Replaced 7 originals · freed 4.2 GB".
  - No Undo or Open Photos buttons there; undo and Photos access stay in
    History, unchanged.
- History: replaced items logged at commit; explicit Keeps logged immediately
  when marked; a replacement copy is marked kept so future scans do not
  re-propose it.

## 4. Persistent Keep memory

- A Keep is remembered per asset across scans, reviews, sessions, presets and
  folder sources (it is preset-independent).
- Future walks skip kept items, and kept items are left out of the suggested
  savings, the "could shrink" count and the kind cards. The list shows them as
  Kept with an un-keep action; a "Show kept" toggle reveals them; un-keeping
  returns the original to the walk (nothing to discard — it was never
  encoded).
- A copy that verifies as not smaller than its original keeps the original
  automatically and joins the same persistent keep memory, so the item is not
  suggested again after the failed attempt.
- No bulk "forget all keeps" in this version.

## 5. Scope fence

- Unchanged: History screen (including undo and Open Photos), onboarding
  structure, settings layout apart from the additions named below, undo
  pipeline, all verification gates, fail-closed replace, invariants 1–8 in
  `AGENTS.md`.
- Changed: report/main-window layout, single stage flow, new comparison
  window, removal of batch Preview screen + auto-replace + post-commit summary
  screen + per-item Preview path, photo format into Settings, onboarding copy
  that names the old Preview/Compress steps, persistent keep marks in storage,
  tests / demo modes / snapshots updated to match.
- The parallel-compressions setting loses its only consumer once only one
  item encodes at a time: remove that setting too.
- Out of scope: bulk forget of keeps, prefetch or parallel review encoding,
  new trim or Live Photo capabilities, any new network use.

## Where this lands in the code

Starting points only — names describe the current tree, not a mandated shape.

- `Sources/ShrinkersApp/ReportView.swift` — left-column layout (savings panel
  and breakdown cards get the list width; stage takes full height).
- `Sources/ShrinkersApp/AssetPreviewStage.swift` — the single stage: original
  + Compress, progress, comparison, decision and variant controls, full-screen
  button.
- `Sources/ShrinkersApp/ComparisonView.swift` — side-by-side view reused by
  the separate comparison window.
- `Sources/ShrinkersApp/PreviewView.swift`, `QueueViews.swift` — batch preview
  flow and summary screen to remove; keep `CompressingView`.
- `Sources/ShrinkersApp/SettingsView.swift`, `LivePhotoView.swift`,
  `VideoTrimSheet.swift` — photo format moves in; Live Photo and trim become
  inline stage actions.
- `Sources/ShrinkersApp/ShrinkersAppMain.swift`, `KeyDownBridge.swift` — new
  key flow (K/C/R/arrows/⇧⌘F), comparison window.
- `Sources/ShrinkersCore/ShrinkersFlow.swift`, `PreparedRunStore.swift`,
  `ReviewSession.swift`, `HistoryLog.swift` — decisions queue, staged-copy
  retention rule, checkpoint commit, persistent keep marks, preset-change
  invalidation.

## Amendments (post-implementation)

- **Comparison style is a setting.** The stage comparison defaults to the
  movable centre bar (original left of the bar, compressed right); side by
  side (two equal panes) is opt-in through Compression Settings
  (`ComparisonStyle` in `CompressionSettings`). Changing it is purely
  presentational: it never discards cached copies or Replace marks.
- **Staged copies are cached until Keep.** A verified compressed copy stays
  in staging across focus moves for every compressed item, not only items
  marked Replace, so a mis-click never throws encoding work away. Keep
  discards the copy, a commit consumes it, and rescans and source switches
  invalidate every cached copy. Changing the preset, photo format or
  compression overrides keeps cached copies, Replace marks and Keep marks;
  each cached copy remembers the settings generation it was encoded under
  and, once that differs from the current one, `canCompressFocused` is true
  again so Compress re-encodes it with the new settings (a copy encoded under
  the current settings still needs no encoding). Variant changes (trim, Live
  Photo action) re-encode through the internal encode path.
- **No two-finger swipe navigation.** Trackpad horizontal swipes over the
  window no longer move focus; arrows, clicks and the full-screen view's
  buttons do.
- **Full screen is the main window in real full screen.** There is no
  separate comparison window (`ComparisonWindow.swift` is gone): ⇧⌘F or the
  stage's expand button puts the main window into macOS full screen
  (`FullScreenComparisonController` in `FullScreenComparison.swift`: clears
  `fullScreenNone`, sets `fullScreenPrimary`, `toggleFullScreen`) and
  `FullScreenComparisonView` covers the window with the comparison edge to
  edge and floating top/bottom bars. The window toolbar is hidden while
  presented; Esc, Close, or leaving full screen any other way closes the
  presentation and returns to the report on the same item; rescans and
  source switches reset it.
- **Fast mode is an opt-in setting.** Off by default and enabled from
  Compression Settings behind a warning and a confirmation alert
  (`fastMode` in `CompressionSettings`, decoded with `?? false`). In fast
  mode: moving focus no longer cancels an in-flight encode, so it finishes in
  the background and its item shows **To verify**; **Compress all** queues
  every remaining compressible walk item (kept, failed, already-staged and
  unplanned Live Photos are skipped; encoding stays serial); and every staged
  verified copy still under review counts as waiting for the next commit, so
  the report-bar Replace action replaces all compressed originals in one run
  without per-item Replace marks; the stage and full-screen Replace buttons
  trigger the same all-at-once commit in fast mode. Keep discards a copy as
  before, automatic verification and the edited-item disclosure still gate
  replacement, and
  turning fast mode off drops the implicit replacement while keeping staged
  copies. Outside fast mode nothing changes: one focused encode at a time,
  focus change cancels it, and commit only replaces explicit Replace marks.
