# v1 implementation notes

Decisions taken while building v1, recorded before shipping because they fill
gaps left open by `docs/intent/shrinkers-intent.md`.

## Replacement sequence (Photos)

The default flow is multi-step and fail-closed at every step.

### 1. Prepare (`ReplacementPipeline.prepare`) — the library is not touched

1. Read metadata: creation date, location, favorite, hidden, edited flag,
   modification date, user albums (PhotoKit) and title, caption, keywords
   (Photos automation via `osascript`; the first call triggers macOS's
   Automation prompt for controlling Photos).
2. Export the item's current version from Photos into a staging file
   (`requestImageDataAndOrientation` for photos, `requestAVAsset` with
   `version = .current` for videos). Edited items are exported as Photos
   renders them. iCloud-only originals are downloaded here only — never
   during a scan.
3. Encode: videos → HEVC (or H.264 override) with `AVAssetReader`/
   `AVAssetWriter`, source resolution, transform/orientation, duration,
   audio AAC and source metadata; photos → HEIC or JPEG at source pixel
   dimensions with EXIF/GPS/TIFF preserved. Live Photos are skipped.
4. Verify the copy with real probes: exists, non-empty, strictly smaller,
   decodes fully (every video frame; structural JPEG EOI / PNG IEND / ISO
   BMFF box layout for photos), displayed dimensions equal (orientation and
   framing), duration within 0.25 s, audio present when the original had it.
5. Keep both files in the run's staging directory and return a `PreparedItem`
   (metadata, original facts, copy facts, sizes, URLs). No Photos asset has
   been created or deleted; no history entry exists yet.

### 2. Preview — the user sees the result first

There are two entry points to the same before/after comparison:

- **Main screen (primary, single item).** With an item focused in the report
  workspace, **Preview Compressed** runs `prepare` for that item into a
  `Staging/Preview-<UUID>` folder (nothing is written to the library) and the
  stage swaps from the original preview to `BeforeAfterComparison` plus the
  verified-facts strip, with **Keep Original** / **Replace Original** in the
  footer. `prepareFocusedPreview()` publishes `focusedPreview`; changing focus,
  settings or source, rescanning, deleting, or starting the batch queue
  discards it (a silent staging cleanup, no history entry). `keepFocusedPreview()`
  records `kept` ("Kept after preview.") and cleans staging. `replaceFocusedPreview()`
  runs the same fail-closed `replace` as the queue, requiring the edited-item
  disclosure when `hasAdjustments` is set; on success the report replaces the
  old snapshot with the new copy snapshot (`copyIdentifier`, `copyBytes`,
  copy UTI, favorite/hidden kept, `.keep` decision), moves focus to the next
  ranked item, and shows **Saved …**. On failure the original stays, the staged
  copy is removed, and the kept reason appears under the stage.
- **Batch preview screen.** `PreviewView` shows the original and the compressed
  copy side by side for the prepared queue, with one item at a time, plus the
  verified facts and the real saving. Images are
drawn by `ZoomCanvasView` (centered fit; pinch, ⌥/⌘-scroll or double-click to
zoom; drag to pan when zoomed). Videos use `AVPlayerView` in each pane. The
user chooses **Keep Original** (staged copy deleted, original untouched,
history records `kept` with reason "Kept after preview.") or **Replace
Original** (runs `replace`). "Keep all remaining" / "Replace all remaining"
apply the choice to the rest of the prepared queue. The run is persisted after
every prepared item and every preview decision in
`Application Support/Shrinkers/PreparedRun.json` (see "Prepared-run
persistence" below), so quitting during preparation or preview does not throw
away completed encodes.

### 3. Replace (`ReplacementPipeline.replace`) — only after approval

6. Import the copy as a new Photos asset (`PHAssetCreationRequest`) carrying
   creation date, location, favorite, hidden and album membership. If the
   original had a title, caption or keywords, apply them through Photos
   automation.
7. Read the new asset back and compare every field with the original's
   metadata (title/caption/keywords as a set). Any mismatch discards the copy.
8. iCloud gate: see below. Unconfirmed discards the copy.
9. Live re-check the original (still present; favorite/hidden/edited state
   and modification date unchanged). A change discards the copy.
10. Save the original into the undo backup store (exported original file or
    folder original) under a fresh record ID. If the backup cannot be written
    the replacement stops and the copy is discarded.
11. Delete the original through `PHAssetChangeRequest.deleteAssets`
    (Recently Deleted, 30-day recovery). Refusal discards the copy and the
    backup.
12. Append the outcome to `History.json`; a history write failure is surfaced
    as a warning but does not undo a verified replacement. Replaced entries
    carry record ID, copy identifier and the undo backup path + metadata.

Any failure before step 11 keeps the original, removes a copy this run created
(and the backup), cleans the staging folder and records the readable reason
in the history and the summary.

### Edited items

The copy encodes the current (edited) rendering. Replacing removes the
unedited original and Photos' revert ability, so the queue refuses to start
while any selected item has edits until the user confirms a dedicated
disclosure sheet. This happens before preparation; the preview still shows
the item so the user can keep it.

### Auto-replace (power-user override)

Compression Settings has "Replace without preview" (default off). When on,
prepare is followed directly by replace for each item, with the same gates.
Stop-after-current works through both stages. History still records backups
so undo remains available.

## iCloud sync confirmation gate

PhotoKit has no public "is this asset uploaded" state. On macOS 27+ it has
`localIdentifierMappingsForSyncedCloudIdentifiers:`, which resolves only
cloud identifiers backed by an iCloud Photos synced record. The app calls it
through the Objective-C runtime so the source still compiles against older
SDKs.

- The original is the canary: if the original itself has a synced iCloud
  record, the library is synced to iCloud and the new copy must also get a
  synced record before the original may go. The app polls up to 120 s.
- If the original has no synced record, there is no iCloud-only copy at risk,
  so no upload wait is required.
- On macOS 13–26 the synced-only lookup does not exist; the gate cannot
  confirm sync and keeps the original. Scanning, compression and preview still
  work there; replacement of Photos originals requires macOS 27+. This is the
  fail-closed reading of invariant 4.

`MachineCapabilities` (Core, derived from the running OS version) mirrors
this for the UI, and is injected into `ShrinkersFlow` (default
`.unrestricted` so unit tests do not depend on the host OS; the app passes
`.current`). For a Photos source without replacement support,
`ShrinkersFlow.photosReplacementBlockedReason` is non-nil: the onboarding
start screen and the report show an `InlineNotice`, the Compress and Replace
buttons (batch preview, main-window stage, auto-replace toggle) are disabled
with the reason in their help text, and `startQueue`, `approvePreview...` and
`replaceFocusedPreview` refuse defensively. Folder sources are never blocked.
`CapabilitiesTests` covers the version threshold, the blocked queue, the
blocked focused replacement (no Photos copy is created) and the folder
exemption.

## History and undo

`History.json` (Application Support/Shrinkers) is append-only. Outcomes are
`replaced`, `kept` (with reason) and `undone`. Kept/replaced entries carry
sizes, resolution, duration, creation date, preset and whether the source was
a folder. Replaced entries also carry:

- `recordID` (stable identifier; older entries fall back to a computed id),
- `copyIdentifier` (the compressed asset / `-shrunk` file),
- `undo`: backup path, the full `ItemMetadata` (date, location, favorite,
  hidden, edited flag, modification date, albums, title, caption, keywords)
  and the original kind.

An undo is a new `.undone` entry pointing at the replaced entry through
`undoneRecordID`; entries are never mutated or deleted. Totals count replaced
entries that have not been undone, so space freed excludes undone items.

### Undo sequence

Photos (`PhotoKitReplacementService.undo`):

1. Require an undoable replaced entry, an existing backup file and the
   compressed copy still present in Photos.
2. Re-import the backup as a new Photos asset with the original metadata
   (same creation path as a replacement copy: PhotoKit fields + Photos
   automation for title/caption/keywords).
3. Read it back and verify every metadata field; any mismatch discards the
   restored asset and keeps the compressed copy.
4. Confirm the restored asset is stored using the compressed copy as the
   iCloud canary; unconfirmed discards the restored asset.
5. Delete the compressed copy through Photos. Refusal discards the restored
   asset (or reports the failure) and keeps the compressed copy.
6. Return the restored asset identifier; the flow appends the `.undone` entry
   and removes the backup.

Folder (`FolderReplacementService.undo`): copy the backup back to the original
path with original timestamps, then move the compressed `<name>-shrunk` file
to the Trash; if that fails, the restored file is removed and the compressed
file stays.

Undo is unavailable (no button, ⌘Z no-op) when no undoer is configured, the
entry is not `replaced`, it is already undone, or its backup file is missing.
The History sheet explains why an undo cannot run and surfaces failure
messages. Folder undo also refuses to overwrite a file that exists at the
original path.

Backups live in Application Support/Shrinkers/Backups/<recordID>/original.*.
`UndoBackupStore.prune()` runs at launch: backups older than 30 days and
oldest backups beyond 5 GB total are removed. History entries remain; their
undo simply becomes unavailable. History shows this retention rule.

## Power-user compression controls

`EncodingOverrides` (persisted with `CompressionSettings` in UserDefaults
under `shrinkers.compressionSettings`, injected via `CompressionSettingsStore`)
applies on top of the selected preset. Every field is optional; nil means the
preset value. The report header keeps only preset, photo format and a small
settings icon; average users never see the sheet.

UI preset labels are **High quality** (`keep4K`), **Balanced** (`balanced`) and
**Smallest files** (`max`); raw cases stay stable for history/settings
decoding. None of them scales media by default: video keeps the source pixel
dimensions and frame rate (re-encoded to HEVC, or H.264 when overridden) and
photos keep their pixel dimensions. **Smallest files** has an explicit opt-in
**Downscale 4K to 1080p** (`EncodingOverrides.downscale4KTo1080p`): videos
with a long edge of at least 3840 px are encoded at 1080p (1920×1080 landscape
or 1080×1920 portrait, aspect fit inside that box, even dimensions; e.g.
4096×2160 → 1920×1012); other presets ignore the flag and smaller videos stay
untouched. By default only the video bitrate target and photo encoder quality
change:

| Preset | UI label | Video at 4K/30 | Photo quality |
|---|---|---|---|
| `keep4K` | High quality | 12.4 Mbps | 90% |
| `balanced` | Balanced | 7.0 Mbps | 80% |
| `max` | Smallest files | 3.5 Mbps | 65% |

The header shows a live detail line derived from `EncodingTargets` with the
active overrides, e.g. `Original resolution · HEVC ~7.0 Mbps at 4K/30 · photos
80% quality`, so the concrete trade-off is visible beside the picker. The
video target scales with output pixel count and frame rate (60 fps doubles it
for the same resolution; with 4K→1080p the target is computed from the 1920×
1080 output). All presets are lossy: photos are re-encoded via ImageIO to HEIC
by default (JPEG or match original if chosen). The encoder quality values are
relative lossy settings, not a guarantee of identical output. The header's
preset detail shows `4K → 1080p · HEVC ~0.9 Mbps at 1080p · photos 65% quality`
when the downscale is active.

- Video codec: HEVC (default) or H.264. H.264 forces 8-bit pixel buffers;
  HEVC keeps 10-bit for HDR sources.
- Video bitrate: bits per pixel per frame, clamped 0.004–0.12 (defaults High quality
  0.050, Balanced 0.028, Smallest files 0.014). Estimator and encoder both use it.
- Keyframe interval: seconds between keyframes, clamped 0.5–10 s (default 2 s).
- Audio bitrate: 64–320 kbps (default 192). Used when audio must be
  re-encoded; already-AAC audio is remuxed untouched by default (see Audio
  handling below), so the override is also the switch that asks for AAC
  re-encoding. The estimator still assumes the resolved audio bitrate.
- Photo quality: 0.1–1.0 (defaults High quality 0.90, Balanced 0.80, Smallest files 0.65).
  Estimator scales the preset bits-per-pixel linearly with the quality ratio.
- Downscale 4K to 1080p: off by default; available/enabled only while Smallest
  files is selected (persisted as `downscale4KTo1080p` in `EncodingOverrides`,
  old settings decode it as false; it also counts as a non-default override so
  "Reset to Presets" clears it and the report shows the Custom badge).
- "Replace without preview" bypasses the preview screen (default off).

The report shows a quiet "Custom" badge whenever overrides differ from the
preset defaults. "Reset to Presets" restores defaults and clears the toggle.
Out-of-range values are clamped at resolution time rather than trusted.

## Encoder targets and audio handling

- Video bitrate = output pixels × fps × bits-per-pixel-per-frame (preset
  defaults above), clamped to 250 kbps–60 Mbps, plus AAC audio bitrate. HDR
  (10-bit) sources are read as 10-bit pixel buffers and encoded as HEVC
  Main10; colour tags are not forced on the writer because AVFoundation
  rejects `AVVideoColorPropertiesKey` for HEVC. With 4K→1080p the output
  dimensions come from `VideoDownscale` (orientation-aware; writer gets the
  scaled natural size, the original preferred transform and
  `AVVideoScalingModeResizeAspect`). Live Photo motion clips keep their own
  dimensions; the downscale applies to regular videos.
- Audio: an already-AAC source track (AAC, HE-AAC, HE-AAC v2, AAC-LD/ELD/
  Spatial) is remuxed packet-for-packet when no audio bitrate override is set
  (`AVAssetReaderTrackOutput` with nil settings into
  `AVAssetWriterInput(mediaType:.audio, outputSettings:nil, sourceFormatHint:)`).
  This preserves 48 kHz/multichannel/spatial audio and skips decode+encode.
  Any other source, or an explicit audio bitrate override, is decoded to PCM
  and re-encoded to AAC at the source sample rate when AAC supports it and at
  the source mono/stereo layout; unsupported rates/channel counts fall back to
  48 kHz stereo (then 44.1 kHz stereo if the writer rejects the settings).
  Tests assert AAC payload byte equality for passthrough, preserved 48 kHz
  stereo/mono from PCM fixtures, and source layout on override re-encode.
- Verification: `CopyVerifying.verify(...downscales4KTo1080p:)` (default
  fallback calls the old method for test/stub conformers) passes the expected
  dimensions computed from the original's displayed size to
  `VerificationRules.failures`. The v1.1 overload
  `verify(...downscales4KTo1080p:photoDownscalesTo12MP:)` adds the photo
  target: conformers that only implement the older overloads keep compiling
  through a default that forwards to them. `PreparedDraft` carries the
  resolved video and photo opt-ins so `ReplacementPipeline.verify` can require
  1080p output only for the opted-in 4K Smallest-files case and ~12 MP only
  for opted-in photos. Encode tests cover 3840×2160 → 1920×1080 and
  4800×3600 → 4000×3000 with verifier acceptance/rejection, and estimator
  tests check the downscaled pixel targets reduce projections only for `.max`.
- Photo quality (HEIC/JPEG): preset defaults above. Output format: HEIC, JPEG,
  or match the original (HEIC/HEIF stays HEIC, anything else becomes JPEG).

## Scan performance and caching

Measured on the reference library (11,152 PhotoKit assets, 64.5 GB):

- Per-asset `PHAssetResource.assetResources(for:)` is the whole cost of a
  scan: ~1.7–2.6 ms per asset. Fetch + basic fields take ~0.2 s for 11k
  assets. The original adapter called `assetResources` twice per asset:
  41.9 s cold; one pass alone was 19–24 s.
- Concurrent resource reads barely help (8 workers 15.3 s vs 19.4 s
  single-thread) because PhotoKit serializes the work.

Three layers cut the open time:

1. **Read-only database shortcut** (`PhotosDatabaseFactsReader` in
   ShrinkersPhotoKit): opens `database/Photos.sqlite` of the matching
   `~/Pictures/*.photoslibrary` with `SQLITE_OPEN_READONLY` and computes the
   footprint of **unedited** assets in one ~0.04 s query. The rule selects only
   local, non-trashed, version-0 rows of the user-facing resource kinds:
   original photo/video `(type 0/1, subtype 1)`, Live Photo motion
   `(3, 18)`, and the 367–699 B sidecars `(5, 9 or 22)`. It is verified
   against PhotoKit: all 10,356 unedited assets matched on both byte size and
   UTI. Assets with `ZADJUSTMENTSSTATE != 0` (825 here), assets missing from
   the DB, or any schema/library mismatch fall back to PhotoKit so edited
   renders, adjustment sidecars (the small property-list resource), and
   original UTIs stay exact. Multiple libraries are resolved by best UUID
   overlap; no database found means the old PhotoKit path still works.
2. **Per-asset cache and incremental refresh** (`CachedLibraryLoader`, change
   tokens from `LibraryChangeGate`): unchanged token reopens from
   `ScanCache.json`; changed token reuses cached facts when modification date,
   edit flag, media type, Live Photo flag and dimensions match. Dates compare
   within 1 ms because JSON seconds-since-1970 round trips drift by ~1e-7 s.
   New/edited items re-read only their own resources.
3. **Progress screen**: `ProgressiveLibraryLoader` emits `ScanProgress` at
   most every 100 ms with `completed/total` over the items that actually need
   a resource read (825 on a cold scan here, 0–few on a refresh) and a linear
   ETA. This is why a refresh usually finishes in ~0.2–0.5 s while a cold scan
   shows a short progress bar instead of a 20 s spinner.

Measured after the shortcut (adapter + flow, same machine):

- Cold adapter scan: **2.75 s** (825 edited assets still via PhotoKit).
- Cold flow scan (including cache write): **2.55 s**.
- Reopen from cache (unchanged): **0.20 s**.
- Reusing all cached assets: **0.24 s**; one changed asset: ~0.2–0.3 s.

The cache never replaces freshness: favorite/hidden/date/size fields come
from the fresh `PHAsset` fetch; the token is captured before loading so a
racing library change leaves the cache stale (safe) rather than claiming to
cover data it missed. Plain-folder sources bypass the Photos cache, token and
database shortcut entirely.

### Finishing stage and scan ownership

The scan is owned by the flow, not by the view that started it: SwiftUI
cancels OnboardingView's `.task` as soon as the scanning screen replaces it,
so `performScan` runs its work in an unstructured task and the cancellation
cannot abandon the scan and leave the UI on "Finishing up". The finishing
work (report ranking, review fingerprint, session decode, cache encode) runs
off the main actor; only the state swap happens on main, and the scan cache
write happens after the report is already on screen. The review fingerprint
is cached per report, so a decision click no longer re-hashes 11k assets
(measured 31 ms → ~0 ms per click).

### Metadata without Photos automation

Title, caption and keywords are read from `Photos.sqlite` read-only
(`PhotosDatabaseMetadataReader`, verified against AppleScript on the
reference library: `ZADDITIONALASSETATTRIBUTES.ZTITLE`,
`ZASSETDESCRIPTION.ZLONGDESCRIPTION`, `Z_1KEYWORDS`/`ZKEYWORD.ZTITLE`). One
single-row lookup takes ~10 ms versus 0.9–3.1 s per `osascript` call. Any
missing library, schema, row or value falls back to Photos automation, and
`verifyCopy` confirms a differing row through AppleScript before failing so a
lagging database cannot reject a valid copy. `"missing value"` from AppleScript
is now normalized to an empty field instead of becoming a keyword.

### Native macOS 27 metadata

On macOS 27 PhotoKit exposes the asset description as `PHAssetExtendedMetadata.caption`
and keywords as `PHAssetExtendedMetadata.keywords`, and `PHAssetCreationRequest`
accepts `caption` and `addKeyword(_:)`. `PhotoKitReplacementService` uses them
when `nativeMetadataAvailable` is true (OS 27+ and a SDK 27 build): the copy is
created with native caption/keywords, readback compares native values, and
Photos automation is only invoked when the title is non-empty (the script
writes all three fields at once, so the full triple is passed) or when the
read-only database lacks a row/differs. Title still comes from the database or
automation because PhotoKit has no title field. Asset resources are created
with `PHAssetResourceCreationOptions.contentType` on macOS 26+ instead of the
deprecated UTI string. Older systems keep the AppleScript path. Native
creation and readback need the real Photos library, so they belong to the
manual acceptance gate; the fallback logic is covered indirectly by the
existing `PhotosScripting` tests.

### Verification overlap

`ReplacementPipeline.prepareDraft` encodes one item; `verify` runs the full
decode check. The flow starts item N+1's encode while item N is still being
verified and collects results in selection order, so verification (measured
2.8–4.6 s per 4K video) hides behind the next encode. On two 4K H.264 50 fps
videos the end-to-end prepare went from ~41 s (metadata + encode + verify
sequential) to ~38 s, and on three 8 MP photos + two 720p clips the batch
prepares in 7.2 s (~1.4 s/item, metadata included). Concurrent video encodes
were measured and rejected: two encodes together took 32.6 s versus 33.3 s
sequential (the hardware encoder is already saturated).

### Prepared-run persistence

`PreparedRun.json` stores the active run directory, planned count, remaining
`PreparedItem`s and results; it is rewritten after every prepared item, after
every preview decision and after every auto-replace step, and deleted when the
run finishes or is discarded. On launch `resumeIfPossible()` restores the
preview queue directly when the staged original and copy files still exist
(no scan, no re-encode); `replace` still re-checks the live original so a
library change keeps the original. Staging folders that do not belong to the
restored run are removed at launch and before each new run, so interrupted
runs no longer leave hundreds of megabytes behind. `HistoryLog` keeps its
decoded entries in memory keyed by file size/mtime, so batch appends avoid
re-reading the whole log each time.

### Scan progress and ETA

`ProgressiveLibraryLoader` reports `ScanProgress` (activity: opening /
measuring / updating / finishing, completed, total, reusedCount, ETA) at most
every 100 ms. PhotoKit and folder loaders emit `measuring` over the items that
need a resource read (all items on a cold scan, only new/changed items on an
incremental refresh, labelled `updating` with the reused count) and a final
`finishing`. `ScanETAEstimator` computes remaining time from completed work
over elapsed time since the pass started; the screen shows an indeterminate
spinner while opening/estimating, then a determinate bar with
`completed of total items · about N seconds left`, what the app is doing
(`Reading file sizes from Photos. Nothing is being changed.`), and that the
user may switch away and come back to a ready report.

## Localization

Same pattern as Keepers: English string literals in code are the keys.
`Text("…")`, `Button("…")` and other SwiftUI literals localize through the
main bundle; code-built strings (flow labels, error/verification reasons,
formatting helpers, count/ETA lines) go through `localized(_:_:)` in
`ShrinkersCore/Localization.swift`, which falls back to the English key when
no translation exists (including in unit tests). Translations live in
`Sources/ShrinkersApp/Resources/{de,es,fr,ja,zh-Hans}.lproj/Localizable.strings`
(346 keys each; no `en.lproj`), and `CFBundleLocalizations` lists
`en, fr, de, es, ja, zh-Hans`. The build script copies only `.lproj` folders
containing `Localizable.strings` into `Contents/Resources`. Unsupported system
languages fall back to the English keys. Placeholders use `%@`/`%d`/`%.Nf`
and are validated against the English keys when adding strings.


## Responsive layout

Main workspaces fill the window instead of a fixed content cap: the report
workspace has no `maxWidth`, its review column scales to 28% of the available
width clamped to 320–420 points and the preview stage takes the rest; the
batch preview drops the old 1240-point cap, the summary drops 1060, and the
compressing screen drops 760 (progress bar capped at 520, results list fills).
Onboarding stays a centered hero column (620/520 points) and sheets keep their
compact modal widths. Checked live at the 920×640 minimum (header controls stay
on one line, stage/footer buttons remain visible) and at 1600×1000 (list grows
to 420 points, preview fills the remainder).

## Native chrome, controls and Liquid Glass

All chrome routes through `Sources/ShrinkersApp/NativeControls.swift` and
uses macOS 26+ SDK styles with the macOS 13–15 bordered/material fallbacks:

- **Top bar is a real window toolbar.** `ReportView`, the standard
  `PreviewView` and `SummaryView` use `.navigationTitle` + `.navigationSubtitle`
  (two-line title block next to the traffic lights) and trailing
  `.toolbar` items. Report toolbar: enlarged segmented preset
  (`.controlSize(.extraLarge)` on 14+, `.large` before, `.callout.weight(.medium)`),
  Photos format menu, icon-only settings button; the preset detail moved to
  the preset picker's `.help`. Preview toolbar shows Edited/Favorite/preset
  as secondary text; Summary toolbar shows completion state/count as the
  native window title/subtitle. No fake custom header bar remains.
- **Bottom bars are floating glass clusters plus a separate primary pill.**
  `.nativeGlassBar(cornerRadius:)` renders a `.glassEffect(.regular, in:)`
  capsule on macOS 26+ (regular material + hairline + shadow before) and
  `.nativeBarButton()` keeps secondary actions as borderless text/icon buttons
  inside it (no glass-on-glass nesting). The primary action
  (`.nativeProminentButton().controlSize(.large)`) sits beside the cluster.
  Report: cluster `[selection summary | Delete…]`, primary `Compress N items`.
  Preview (standard + full-screen): cluster `[Item x of y | Keep/Replace all
  remaining | Keep Original]`, primary `Replace Original`; full-screen top bar
  is the same glass cluster with Close. Summary: cluster `[Open Photos | Undo
  Last Replacement]` + primary `Scan again`. Compressing floats its Stop
  button bottom-trailing. Bottom bars are attached with `.safeAreaInset` and
  use a transparent window background, not `.bar` + `Divider()`.
- **Buttons**: `.nativeProminentButton()` → `.glassProminent` (macOS 26+) /
  `.borderedProminent`; `.nativeButton()` → `.glass` / `.bordered`;
  `.nativeIconButton()` → `.glass` circle / bordered circle from 14+;
  `.buttonBorderShape(.roundedRectangle(radius: 12))` is baked into both action
  helpers on 14+ (onboarding's explicit `.nativeActionButtonShape()` remains
  harmless). Main action buttons use `.controlSize(.large)`; destructive
  actions are neutral glass with a trash icon and get red only in the native
  confirmation alert (no red-tinted toolbar buttons). Primary CTAs carry SF
  Symbol icons (`eye`, shrink arrows, trash, undo, refresh) where they add
  meaning; decision buttons stay text-only.
- **Interactive elements**: row selection is a native macOS checkbox
  (`Toggle` + `.toggleStyle(.checkbox)`) with hover highlight and a neutral
  focus-row wash (accent reserved for compression selection); category cards
  keep interactive glass with square checkmark/minus/empty indicators;
  All / None / Invert are borderless accent text buttons; list dividers are
  inset and softened. Hover only changes the row fill/stroke.
- **Liquid Glass surfaces**: `.nativeGlassCard(cornerRadius:interactive:)` and
  `.nativeGlassPill()` use `.glassEffect(.regular, in:)` on macOS 26+
  (interactive for clickable cards) and `.regularMaterial` before, with a
  subtle lift shadow on cards. Applied to savings/summary/review/preview
  panels, category cards, badges, preview header chips, comparison labels,
  video/zoom chrome and history/result rows. Onboarding CTAs are glass buttons
  sharing the 12-point shape; comparison overlay chrome uses glass pills with
  borderless buttons and the system slider.
- **Motion**: `nativeNumericTextTransition()` on savings/space-freed/selection
  summary figures, `nativeSymbolReplaceTransition()` on category indicators,
  spring phase transitions, fade/scale for the Compressing overlay and
  fade for prepared preview content; all respect Reduce Motion. Row hover
  uses a short easeOut.
- Native pickers, menus, toggles, sliders, alerts, sheets, context menus and
  menu-bar commands are untouched.

## Main-window preview

The report opens as a workspace: header, savings, compact per-kind cards,
a thumbnail list on the left (`ReviewColumn`/`ItemRow`) and a large preview
stage (`AssetPreviewStage`) on the right. `ShrinkersFlow.focusedAsset` defaults
to the largest item and follows row clicks (`focus(on:)`). The stage shows the
original; once **Preview Compressed** prepares a `focusedPreview` for that
item, the same stage is the before/after comparison (shared
`PreparedFactsStrip`, zoom/pan divider, sync video) with Keep/Replace Original.
Nothing writes to the library until Replace Original. Staged previews for
focus/settings changes or a new scan are deleted immediately; an in-flight
encode notices the bumped `focusedPreviewGeneration` and removes its folder
when it returns. A leftover `Preview-*` folder from a quit is swept by
`cleanStaleStaging` at launch.

- Photos source: `PhotoKitPreviewLoader` (ShrinkersPhotoKit, AppKit allowed for
  `NSImage` like Keepers) requests a 2400 px fit image or a 1600 px cache-less
  thumbnail via `PHImageManager`, and a playable `AVAsset` via
  `requestAVAsset(forVideo:)`; results are memory-cached (160 MB). Read-only;
  PhotoKit may fetch iCloud-optimized bytes when an item is viewed (never
  during the scan itself). Video poster + asset load in parallel; a missing
  asset falls back to the poster or a "Preview unavailable" label.
- Folder source: local file path from `AssetSnapshot.localIdentifier`,
  downsampled with ImageIO for stage/thumbnails, `AVPlayerView` for video.
- Demo: `DemoMode.previewFile(for:)` generates synthetic JPEG/MOV fixtures in
  the demo temp directory.
- Autoplay: `VideoPreviewItemView` (PhotoKit) and `VideoPreviewView(url:autoPlay:)`
  (folder/demo, `autoPlay: true` from the stage) call `AVPlayer.play()` when a
  video loads or the focused item changes. Playback runs once and then stops
  at the end; manual pause is respected on SwiftUI updates. The side-by-side
  review panes keep manual playback so original/compressed audio does not
  overlap.

Numbers: on the reference library, a 2400 px preview loads in ~0.25 s (first
request), a cached re-request in ~0.0001 s, and a 92 s video's `AVAsset` loads
in ~0.08 s. Focus transitions are covered by `FocusTests` in Core.

## Bulk selection

`ShrinkersFlow.selectAll()`, `deselectAll()`, `invertSelection()` and
`toggleSelection(of: kind)` apply one batched decision update to selectable
items only (Live Photos, unknown sizes and skipped media are untouched),
persist the session once, and leave the preview focus alone. `selectionState(for:)`
returns `unavailable / none / partial / all` so the category cards can act as
select-all toggles with a check/minus/empty indicator. The review column has
**All / None / Invert** buttons; Edit-menu commands bind ⌘A, ⇧⌘A and ⌥⌘A.
Nothing is selected when a scan opens: the implicit threshold defaults to
`nil`, so the user opts in items (row checkbox, category card, **All**, menu
command). An explicitly set threshold can still select items over that cutoff;
explicit `.keep` / `.compress` decisions always win. **None** writes explicit
`.keep` decisions for every selectable item. Covered by `BulkSelectionTests` in
Core.

## Deleting unwanted items

Deletion reuses the existing `PhotosReplacing.deleteOriginals` seams:
`PhotoKitReplacementService` fetches the `PHAsset`s and calls
`PHAssetChangeRequest.deleteAssets` (Photos moves them to Recently Deleted,
30-day recovery); `FolderReplacementService` moves files to the Trash with
`FileManager.trashItem`. No direct file deletion ever targets a Photos
library.

- Entry points: the report bottom bar **Delete…** acts on the selected
  (compression-eligible) items; the preview stage footer **Delete…** and each
  row's context menu act on that single item, so Live Photos, skipped and
  unknown-size items can be deleted too. Edit → **Delete Selected…** (⌫) maps
  to the selected items.
- `ShrinkersFlow.requestDeletion(of:)` only stages `pendingDeletion` and shows
  the confirmation alert; nothing is removed until `confirmDeletion()`.
  The alert states item count, freed bytes and recovery location
  (Recently Deleted in Photos / Trash). Cancel clears the stage.
- On success, the in-memory report drops the deleted identifiers, decisions
  and focus move to the next item, and the session is persisted. The scan
  token changes on the Photos side, so the next reopen refreshes
  incrementally; the stale cache cannot claim the deleted items still exist.
- Each deleted item is appended to History as a `.deleted` entry with reason
  `Moved to Recently Deleted.` / `Moved to the Trash.`; `HistoryTotals`
  tracks `deletedCount`, `deletedBytes` and `spaceFreedBytes` (saved + deleted).
  In-app undo stays limited to replacements; deleted items are recovered
  through Photos' Recently Deleted or the system Trash.
- Partial/total failures and thrown errors leave surviving items in the
  report, keep their history unchanged, and surface a failure alert; a
  successful partial deletion keeps the failed items visible.
- `--demo-delete` sets the default threshold explicitly and opens the
  confirmation for that selection. Covered by `DeleteTests` in Core.

## Live Photos

Unedited Live Photos are handled one at a time in the main-window stage;
bulk selection still skips them and the report labels them "Preview to
choose". Focused stage footer shows **Convert to Still** and **Compress Live
Photo**. Each opens a sheet with **Original Photo** / **Motion Frame**:
Motion Frame plays and scrubs the paired `.pairedVideo` resource in AVPlayer
(`PhotoKitPreviewLoader.liveMotionURL` writes it to a temp cache on focus;
the demo uses a generated clip); the current time becomes
`LivePhotoPlan.stillFrameTime`. **Preview** calls
`flow.prepareFocusedLivePreview(action:stillFrameTime:)`, staging a verified
copy without touching Photos; **Keep Original** / **Replace Original** follow
the normal gate. Edited Live Photos are skipped everywhere.

- **Core plan and draft.** `LivePhotoAction` / `LivePhotoPlan` live in
  `LivePhoto.swift`. `ExportedOriginal` carries optional paired-video URL,
  type and size (byteSize is still+motion); `PreparedDraft` / `PreparedItem`
  add optional `outputKind`, `livePhotoAction`, `livePhotoStillFrameTime`,
  `copyMotionURL` with defaults so older prepared runs still decode.
  `MediaCompressing.compressLivePhoto`, `CopyVerifying.verifyLivePhoto` and
  `PhotosReplacing.verifyOutputKind` are protocol requirements with
  fail-closed defaults; existing test doubles/exporter conformers keep
  compiling. The pipeline rejects Live Photos without an explicit plan and
  edited Live Photos.
- **Encoding.** `LivePhotoEncoder` (Encode target) handles both outputs.
  Original still: `PhotoTranscoder` keeps metadata including MakerApple key
  17 and content identifier; motion frame: `LivePhotoFrameExtractor` uses
  `AVAssetImageGenerator` with `appliesPreferredTrackTransform` (tested dims
  match `MediaProbe.videoFacts` display dims, e.g. 1308×1744 from a rotated
  1744×1308 track) and writes the frame with EXIF/GPS/MakerApple preserved.
  Paired motion: `VideoTranscoder.transcode(..., preserveTimedMetadata: true)`
  copies all metadata tracks via `AVAssetReaderOutputMetadataAdaptor` /
  `AVAssetWriterInputMetadataAdaptor` (orientation, per-frame
  live-photo-info, still-image-time). For a chosen motion frame, the
  `com.apple.quicktime.still-image-time` marker is retimed to the selected
  frame and the stale still-image transform/reference-dimensions items are
  dropped; asset-level content identifier stays. Convert-to-still writes only
  the still.
- **Verification.** `MediaVerifier.verifyLivePhoto` checks aggregate original
  vs copy size (still + motion), still full decode, still dimensions against
  the original still (or the original motion video's displayed dims when a
  frame was chosen), and for compressed Live Photos motion full decode plus
  duration/dimensions/audio rules; failure keeps the original. Replace adds
  `verifyOutputKind`: a compressed Live Photo must read back as
  `PHAsset.mediaSubtypes.contains(.photoLive)` with still + paired-video
  resources, and a converted still must not be Live; otherwise the copy is
  discarded and the original kept. A reference unedited Live Photo on disk
  (still 4032×3024 HEIC 1.66 MB + motion 2.22 MB) encoded to 1.66 MB still +
  405 KB motion with 3 metadata tracks, content identifier preserved,
  MakerApple key 17 preserved, and passed the verifier; a motion-frame still
  produced 1308×1744 with the marker at the selected time. PhotoKit library
  insertion/pairing itself is guarded fail-closed rather than exercised in
  automated tests (the test library is not touched).
- **Replace, report, undo.** `ReplacementContext` carries output kind and
  optional paired-video copy URL; PhotoKit `createCopy` adds `.photo` +
  `.pairedVideo` resources for Live Photos (`supportsAssetResourceTypes`
  returns true) and keeps the existing metadata/album/cloud gates. Backups
  store both files (`UndoBackupStore.storePair`), `HistoryUndo` gains optional
  `backupMotionPath`, and PhotoKit undo restores a Live Photo pair (or plain
  photo/video as before). Flow report updates mark the new asset as
  Live Photo for compressed output, plain Photo for converted output, with
  copy-fact dimensions. History kind stays `livePhoto` for the source.
- **Demo and tests.** `DemoStore`/exporter generate a real still+motion pair;
  `DemoCompressor` calls the real `ShrinkersMediaConverter` for live, and
  `DemoVerifier` delegates to the real `MediaVerifier.verifyLivePhoto`.
  `LivePhotoPipelineTests`, `LivePhotoFlowTests` and
  `LivePhotoEncoderTests` cover plans, frame extraction, aggregate
  verification, output-kind rejection, convert/compress replacement, Keep,
  edited refusal, and undo-pair backup. `--demo-live` focuses the demo Live
  Photo stage.

## Compressed preview comparison and full-screen mode

The compressed-copy preview is a single before/after canvas
(`BeforeAfterComparison` in ComparisonView.swift) instead of two panes:

- `ComparisonCanvasView` hosts two CALayers (original, compressed) with the
  same zoom/pan transform and masks split at `divider`; dragging the SwiftUI
  centre handle changes the divide. Images are loaded through ImageIO (max
  4096 px, orientation applied); videos use two `AVPlayerLayer`s. The
  original is the clock and audible; the compressed player is muted and
  re-synced when drift exceeds 180 ms. Both autoplay when an item appears.
- Chrome: Original / Compressed labels (with % saved), pinch/⌥/⌘-scroll,
  smart-magnify and double-click zoom (fit ↔ actual pixels), drag to pan when
  zoomed, plus −/fit/100%/+ buttons; for videos a play/pause button, time
  labels and scrubber (pause during drag, resume on release). The same chrome
  is used in the standard screen and the full-screen overlay.
- **Inspection aids for visually transparent compression.** A photo at
  Balanced (HEIC quality 0.80) can look identical in the fit-scale split: the
  demo 8K-labelled staging pair measured 43,098 B (original JPEG) → 10,977 B
  (copy HEIC) with PSNR 37.7 dB and mean absolute channel difference 0.73/255,
  so the wipe has little to show without zooming. The **Difference** toggle
  (photos only) draws the per-pixel absolute difference of the two upright
  THUMBNAIL-scale images in sRGB, amplified ×32 on black, labelled
  `Difference ×32`, and hides the divider/labels; it caches per item and
  resets when the comparison identity changes. The **100%** button asks the
  canvas to zoom to native-pixel scale (`actualZoom` from source dimensions and
  backing scale); hover/ help labels explain both. Staged files themselves
  differ (`original.jpg` vs `copy.heic`), so the mode is a readability fix, not
  a data-path fix.
- `ShrinkersFlow.previewViewedIndex` moves over remaining prepared items
  (`previewFocusPrevious/Next`) and jumps to the first item of another media
  kind (`previewFocusPreviousKind/NextKind`). `keepPreviewViewed` /
  `approvePreviewViewed` decide the viewed item; deciding ahead of the queue
  cursor first moves that one item to the cursor so the sequential pipeline
  and existing `approvePreviewCurrent` paths stay intact.
- `previewFullscreen` switches `PreviewView` into the Keepers-style dark
  full-window overlay: top bar with "N of M" and Close, the same comparison
  canvas with zoom/play controls, and Keep Original / Replace Original (plus
  keep/replace all remaining). Return/Enter toggles the overlay, Esc closes,
  Space toggles video playback, Left/Right navigate items, Up/Down jump
  between media kinds, and horizontal trackpad swipes move previous/next.
  Key handling uses the macOS 13 `KeyDownBridge` local monitor (no
  `.onKeyPress`); `Replace Original` no longer claims the Return key.
- Demo flags `--demo-preview-photo`, `--demo-preview` and
  `--demo-preview-fullscreen` make the standard/full-screen batch states
  launchable without Photos; `--demo-focused-preview` prepares the compressed
  preview for a photo in the main-window stage (no replacement). `--demo-live`
  focuses the demo Live Photo. Core
  navigation/decision ordering is covered by `PreviewNavigationTests`; the
  main-stage prepare/keep/replace/disclosure/invalidation paths are covered by
  `FocusedPreviewTests`. Video previews hold the `AVAsset` and give each
  `AVPlayer` a fresh `AVPlayerItem`: reusing one `AVPlayerItem` across players
  throws in the display cycle (it crashed when a preset change dismissed the
  video comparison back to the original preview).

## First-launch home

`OnboardingView` uses a calm, centered landing: the generated app icon, one
headline ("Shrink large photos and videos."), a material example card showing
a 4K clip shrinking from 480 MB to ~54 MB at Balanced (88% smaller), two
equal-width actions (green **Scan my library** primary, neutral **Open a
folder…** secondary), and a single reassurance line with a shield icon:
"Nothing changes until you approve each copy." The backdrop is the window
background with two soft radial brand/accent washes. Denied Photos access
shows the same visual language with a lock tile and **Open System Settings**.
The previous tagline, explanatory paragraph and "Free and open source" footer
stay removed. Demo snapshot temporarily disables demo mode to capture both
real actions. Covered visually in English and French live captures.

## Demo mode

`--demo` uses an in-memory library and generated real media (JPEG photos,
short H.264 video) so the preview truly zooms and plays without Photos. Scene
flags: `--demo-onboarding`, `--demo-history`,
`--demo-settings`, `--demo-disclosure`, `--demo-preview`,
`--demo-preview-photo`, `--demo-compress`, `--demo-snapshot <dir>`.

## Photo downscaling to 12 MP (v1.1)

`PhotoDownscale` (Core) is the photo counterpart of `VideoDownscale`:
`EncodingOverrides.downscalePhotosTo12MP` (default false, old settings decode
it as false, counts as a Custom override and is cleared by Reset to Presets)
applies only while **Smallest files** is selected. Photos above the classic
12 MP size (`triggerPixelCount` = 4032×3024) are encoded at about 12,000,000
pixels with a uniform scale factor (8064×6048 → 4000×3000, portrait keeps its
orientation); a 4032×3024 photo is left alone. Regular photos only: Live
Photo stills and motion clips keep their dimensions. `PhotoTranscoder` renders
the scaled `CGImage` with high interpolation at the target dimensions and
preserves orientation/EXIF/GPS; `SavingsEstimator` projects the reduced pixel
count; `MediaVerifier` requires the target dimensions through the 5-parameter
`verify(...photoDownscalesTo12MP:)` overload; `PreparedDraft` carries
`photoDownscalesTo12MP`. The preset detail line gains `photos 12 MP, N%
quality` for the two combos where it is on. Settings shows the toggle under
Photos, disabled unless Smallest files is selected. `PhotoDownscaleTests` and
`EncodePipelineTests.downscalesLargePhotosTo12MPOnlyForSmallestWithOptIn`
cover the target math, preset gating, estimator, legacy decoding, draft
flags, the real HEIC encode (dimensions, full decode, GPS/orientation,
verifier accept/reject) and the untouched cases.

## Parallel compressions (v1.1)

`CompressionSettings.maxConcurrentCompressions` (1...4, default 1, clamped on
init/load/decode; stale settings without the key decode as 1) is persisted
with the other compression settings and shown in Compression Settings as
**Parallel compressions** (`One at a time` … `4 at a time`).

- `maxConcurrentCompressions == 1` keeps the original sequential path
  (`prepareSequentially`): one encode at a time and the next encode overlaps
  the previous full-decode verification.
- Values above 1 use `prepareInParallel`: a task group keeps up to K items
  in flight, each running its own `prepareDraft` → `verify`; results are
  absorbed in selection order and persisted after every absorbed item, so
  the preview queue keeps its order. The progress screen shows the most
  recently started item. Stopping stops starting new items and lets the
  in-flight ones finish; replacement stays sequential on every path.
  Measured earlier concurrent video encodes on the same hardware encoder
  gain little; parallel runs mainly help batches of photos. `ParallelCompressionTests`
  proves the sequential default (`maxActiveCompressions == 1`), that limit 2
  overlaps two encodes, selection order is preserved, and settings
  decode/clamp/persist safely.

## Video trimming

A regular video in the focused stage can be trimmed before replacement.
`TrimRange` (Core) is an intersected, millisecond-rounded slice of the
timeline: at least 0.5 s, strictly shorter than the source
(`resolved(forTotalDuration:)`). `SavingsEstimator` scales projections and
savings by the kept fraction; `canTrimFocusedAsset` is true only for regular
videos of at least one second with no staged preview. `prepareTrimmedFocusedPreview`
sends the range through `ReplacementPipeline.prepareDraft` → `compress(trimRange:)`
→ `prepare(trimRange:)`: `VideoTranscoder` limits the `AVAssetReader` with
`timeRange` and starts the `AVAssetWriter` session at the slice start, so the
copy begins at zero and keeps the source dims/audio/metadata. `PreparedDraft`
and `PreparedItem` carry the resolved `TrimRange` (optional, so persisted runs
decode as nil); verification receives `expectedDuration` through the 6-arg
`CopyVerifying.verify` and `VerificationRules.failures`, so duration is checked
against the chosen slice rather than the full original. Photos and Live Photos
with a range are kept with a reason before any encode. The focused stage shows
the trim sheet (`VideoTrimSheet`, custom two-handle bar whose handle drags
pause the preview and seek it to the boundary frame), then plays the
trimmed copy directly instead of the before/after sync comparison; Replace and
Undo are the normal focused paths. Trimming is not offered in bulk selection.

## What automated tests can and cannot cover

Covered: scan/estimates/selection, flow state machine (prepare → preview →
keep/approve → summary, auto-replace, stop), overrides and their estimates
and persistence, every pipeline gate and cleanup path with fakes, real
HEVC/H.264/HEIC/JPEG encoding and verification on generated fixtures with
audio and rotation, photo and video downscaling, video trimming ranges and
encodes, parallel compressions,
machine capability gating, folder scan/replace/undo, backup store pruning,
history outcomes/totals/decoding, session persistence, AppleScript codec
escaping/parsing.

Not covered by automated tests because they need the user's real Photos
library and permission prompts: live Photos fetch/creation/deletion, Photos
automation against the real app, native macOS 27 caption/keyword creation
and readback, iCloud sync confirmation, Photos undo against a real library,
and the resulting Recently Deleted behaviour. Those remain manual acceptance
gates.
