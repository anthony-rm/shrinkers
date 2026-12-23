# Shrinkers

**Keep every photo and video, at a fraction of the space.**

Shrinkers is a free, open-source macOS app that finds what is taking room in
your iCloud Photos library and makes smaller copies of the files you choose to
keep. It scans on your Mac, compresses on your Mac, shows you each compressed
copy next to the original, checks everything before anything is removed, and
lets Apple Photos move the originals to Recently Deleted. Nothing is uploaded
anywhere.

Part of [Lightfast](https://github.com/anthony-rm/lightfast) — [Keepers](https://github.com/anthony-rm/keepers) · Shrinkers · Glimmers (soon).

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-orange)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![Tests: 186](https://img.shields.io/badge/tests-186%20passing-brightgreen)

<img src="docs/assets/shrinkers-report.png" width="860" alt="Shrinkers scan report: estimated savings, videos/photos/Live Photos cards, largest items list and preview stage">

Status: early alpha, app version 0.2.0 — the v1 scope is feature-complete.
Also included: macOS 27 capability warnings, native PhotoKit captions/keywords
on macOS 27, optional 12 MP photo downscaling and optional parallel
compressions. Product intent:
[`docs/intent/shrinkers-intent.md`](docs/intent/shrinkers-intent.md);
implementation decisions:
[`docs/specs/v1-implementation-notes.md`](docs/specs/v1-implementation-notes.md).
Interface languages: English, French, German, Spanish, Japanese and Simplified
Chinese.

## Why Shrinkers?

iPhones record video at a bitrate the picture doesn't need, so iCloud fills up
with files far larger than they have to be. The usual answers are paying for
more storage or deleting memories. Shrinkers is the third option: re-encode
the media you keep into smaller copies (HEVC video, still HEIC/JPEG) and
replace the oversized originals — only after you've seen the result.

## Principles

- **Your media stays on your Mac.** No account, no server, no telemetry, no
  ads. No network code and no analytics SDKs; iCloud-only originals are
  downloaded through PhotoKit only when you ask to preview or compress them.
- **Nothing is removed until its replacement is verified.** The smaller copy
  is written, checked and shown to you first; if any check fails, the original
  stays.
- **Photos does the deleting.** Originals go through Apple Photos, so they
  land in Recently Deleted with 30-day recovery.
- **Every replacement can be undone while its backup is kept.** A copy of the
  original and its metadata is stored before deletion; History and ⌘Z restore
  it and remove the compressed copy.
- **You choose every file.** Kept is the default.
- **Free and open source.** MIT licensed.

## A look inside

<img src="docs/assets/shrinkers-preview.png" width="860" alt="Before/after preview in the main window: original on the left, compressed copy on the right, verified facts and real saving below">

<img src="docs/assets/shrinkers-history.png" width="860" alt="History sheet: space freed, replaced and kept items, undo available while backups are kept">

<img src="docs/assets/shrinkers-onboarding.png" width="520" alt="Onboarding: scan large photos and videos, nothing changes until you approve each copy">

*(Screenshots are captured from the built-in demo library using `--demo`; no personal photos are involved.)*

## What it does

- **Scan read-only.** Photos library via PhotoKit (hidden items included),
  or a plain folder (including Google Drive / Dropbox local folders). Sizes
  Photos reports without downloading are measured; anything unknown is counted,
  not guessed. A cold scan takes about 2–3 s: unedited sizes come from one
  read-only pass over the Photos database, edited items still come from
  PhotoKit. The last scan is cached: an unchanged library reopens in about
  0.2 s, and after edits only new or modified items are re-read.
- **Estimates.** Presets **High quality**, **Balanced** and **Smallest
  files** with estimated savings by Videos, Photos and Live Photos (Live
  Photos are chosen per item in the preview, not bulk-selected). Every preset
  keeps the original pixel dimensions by default; **Smallest files** can
  optionally downscale 4K-and-larger videos to 1080p and photos above 12 MP to
  12 MP. Video bitrate targets
  scale with pixel count and frame rate (4K/30 HEVC ~12.4 / ~7.0 / ~3.5
  Mbps); photo quality is 90% / 80% / 65%.
- **Delete unwanted items.** Select items and use **Delete…** in the bottom
  bar, or **Delete…** on the preview footer / row context menu for a single
  item (including Live Photos and skipped items). Photos items go to
  **Recently Deleted** through PhotoKit (recoverable for 30 days); folder
  files go to the **Trash**. A confirmation states the freed space and where
  to recover; deleted items are recorded in History and the report updates
  immediately.
- **Preview right in the main window.** As soon as the library opens, the
  largest item is shown in a preview stage (photos zoom, videos start playing
  automatically when focused) beside a
  thumbnail list of the largest items; click any row to preview it, tick its
  checkbox to include it; your ticks resume after relaunch while the library is
  unchanged. Nothing is selected when a scan opens. Bulk selection: **All**,
  **None**, **Invert** above the item list; click a **Videos / Photos**
  category card to select or deselect that whole kind; ⌘A / ⇧⌘A / ⌥⌘A in
  the Edit menu.
- **Preview the compressed version before replacing, right on the main screen.**
  With an item focused, **Preview Compressed** encodes a verified copy into
  staging (the library is untouched) and turns the stage into a before/after
  comparison: original on the left, compressed result on the right, with a
  draggable centre bar, pinch/scroll/double-click zoom, a 100% button for
  actual-pixel inspection, and a Difference toggle (photos) that shows the
  pixel changes amplified ×32 on black; the verified facts and real saving
  sit underneath. Videos autoplay in sync with a play button and
  scrubber. Choose **Keep Original** (discard the staged copy) or **Replace
  Original**; only that click replaces the item in Photos, and the list updates
  in place with the new compressed size. Changing focus or settings discards
  the staged preview. Edited items still require the edits disclosure before
  replacement.
- **Live Photos, on your terms.** Focus an unedited Live Photo and choose
  **Convert to Still** (drops motion; becomes a regular photo) or **Compress
  Live Photo** (re-encodes both the still and motion so it stays a Live
  Photo). In either sheet choose **Original Photo** or scrub the motion clip
  under **Motion Frame** and use the current frame as the still; motion-frame
  stills are limited to the motion clip's pixel dimensions, shown in the
  verified facts. Preview shows the still comparison; **Replace Original**
  only after the copy reads back as the expected media type (including a
  paired Live Photo). Edited Live Photos are skipped; use the preview stage
  per item (bulk selection skips Live Photos).
- **Compress first, replace later (batch).** Selecting several items and
  pressing **Compress N items** prepares all verified copies without touching
  your library, then opens a before/after **Preview** screen for the queue:
  original on the left, compressed copy on the right, with a draggable centre
  bar to wipe between them. Pinch, ⌥/⌘-scroll, double-click, drag or the
  zoom/100% buttons zoom/pan; **Difference** shows amplified pixel changes
  for photos; videos autoplay in sync with a play button and scrubber.
  Press **Enter** for full-screen preview mode with the same bar and
  Keepers-style navigation: ←/→ previous/next item, ↑/↓ previous/next media
  kind, Space play/pause, Enter/Esc close. Each item gets **Keep Original** or
  **Replace Original** — replacement in Photos and iCloud happens only on that
  click. Bulk selection skips Live Photos; use the focused stage to handle
  them individually.
- **Compress on-device.** Video → HEVC at the same resolution (unless the
  Smallest files 4K→1080p option is on), orientation and duration, audio
  kept, metadata copied. Photos → HEIC, JPEG or original format at original
  pixel dimensions (or about 12 MP when the Smallest files **Downscale photos
  to 12 MP** option is on; regular photos only, Live Photos keep full
  resolution). Already-AAC audio is passed through untouched; other
  audio is re-encoded to AAC at the source sample rate and mono/stereo layout
  when supported. Edited items require explicit confirmation before the queue
  starts.
- **Trim videos in place.** Focus a regular video in the main stage and press
  **Trim…** to drag start and end handles over the timeline; dragging a handle
  pauses the preview on that boundary frame (first kept frame for the start
  handle, last kept frame for the end handle), and the sheet shows the
  selected runtime and an estimated copy size. **Trim & Compress** encodes
  only that range at the current preset and verifies the copy against the
  trimmed duration, then shows the trimmed copy with its facts; **Replace
  Original** moves the full original to Recently Deleted and Undo restores
  it. Live Photos and clips shorter than one second can't be trimmed.
- **Verify fail-closed.** Copy must exist, be strictly smaller, decode fully,
  keep the expected dimensions (source, or 1080p / ~12 MP when the Smallest
  files downscale options are on), duration within 0.25 s of the source — or
  of the chosen trim range — and audio presence.
- **Replace safely.** The copy is imported into Photos with capture date,
  location, favorite, hidden state and album membership; title, caption and
  keywords are carried through Photos automation (on macOS 27 caption and
  keywords are native PhotoKit fields, so macOS only asks for Automation
  access when a title has to be copied). The new asset is read back and
  compared; the original is live-rechecked and only then moved to Recently
  Deleted. On iCloud Photos libraries the copy must be confirmed synced
  first, which requires macOS 27; older systems keep the original and the app
  warns before you start.
- **History and Undo.** Every edit is appended to History: replaced items with
  sizes and saved space, kept items with the reason, undone items. Undo from
  History or Edit › Undo Last Replacement (⌘Z) while the original's backup is
  kept (30 days, up to 5 GB). The undo copy of the original is restored with
  its metadata and albums, the compressed copy is removed.
- **Power-user compression controls.** Compression Settings… (⌘,) offers
  overrides on top of the preset: video codec HEVC or H.264, custom bits per
  pixel per frame, keyframe interval, audio bitrate, photo quality, parallel
  compressions (1–4 items at a time; one by default), and an option to
  replace without opening the preview. **Downscale 4K to 1080p** and
  **Downscale photos to 12 MP** are explicit opt-ins for Smallest files only;
  other presets keep the original pixel dimensions. Average users only ever
  see the three presets.
- **Folder source.** Compressed copies are written next to the originals as
  `<name>-shrunk.<ext>` with original timestamps, then originals move to the
  Trash; History undo puts them back.
- **Demo mode.** `--demo` runs the whole flow on an in-memory library with
  generated media, without touching Photos.

## Known limitations

- **Replacing originals in Photos requires macOS 27.** That is the first
  macOS with PhotoKit's synced-only iCloud lookup, which the fail-closed
  "copy is safely in iCloud before the original goes" check needs. On macOS
  13–26 you can still scan, compress, preview and use folder sources in full;
  Photos originals are kept, and the app says so on the start screen and on
  the report instead of failing at the end.
- **Live Photos are handled one at a time.** Bulk selection skips them, and
  edited Live Photos are skipped everywhere.
- **Trimming is per video in the focused stage.** Bulk selection has no trim
  step; trimmed copies keep the preset's bitrate for the kept range.
- **Undo is time- and size-limited.** Original backups are kept 30 days and
  up to 5 GB; older entries stay in History but can no longer be undone.
- **Building from source needs the macOS 27 SDK** (Xcode 27 or macOS 27
  Command Line Tools). The built app still runs on macOS 13 or later.

## Install

### Download the app (unsigned, ad-hoc signed)

[Download the latest release](https://github.com/anthony-rm/shrinkers/releases/latest) — a universal build for Apple Silicon and Intel, for macOS 13 Ventura or later. Replacing originals in Photos requires macOS 27: on macOS 13–26, scanning, compression, previews and folder sources work, Photos originals are kept, and the app warns before you start.

Shrinkers is free and open source, and the downloadable build is **not notarized by Apple** (there is no paid Developer ID certificate). macOS Gatekeeper will therefore warn the first time you open it. Only download Shrinkers from this repository's Releases page.

1. Download `Shrinkers-<version>.zip` and unzip it.
2. Move `Shrinkers.app` to your Applications folder.
3. First launch:
   - **macOS 15 Sequoia or later:** double-click Shrinkers, dismiss the warning, then open **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway**, authenticate, and click **Open Anyway** again.
   - **macOS 13–14:** Control-click (or right-click) `Shrinkers.app` → **Open** → **Open**.
   - **Terminal alternative** (removes or clears the download quarantine flag, works on all versions):

     ```bash
     xattr -dr com.apple.quarantine /Applications/Shrinkers.app
     open /Applications/Shrinkers.app
     ```

     If macOS says Shrinkers "is damaged and can't be opened", this is the quarantine flag talking — run the `xattr` command above, do not move the app to the Trash. Never disable Gatekeeper globally.
   - The release notes include the zip's SHA-256 checksum; verify your download with `shasum -a 256 Shrinkers-<version>.zip`.
4. On first launch, give Shrinkers access to your photo library when macOS asks. Shrinkers reads through PhotoKit; Photos performs any deletion. If something feels wrong, originals are in **Recently Deleted** in Photos for 30 days.

### Homebrew (tap)

```bash
brew tap anthony-rm/lightfast
brew trust --cask anthony-rm/lightfast/shrinkers
brew install --cask anthony-rm/lightfast/shrinkers
```

`brew trust` is Homebrew 7's trust step for third-party taps; on older Homebrew that doesn't have the command, skip it. `brew upgrade --cask shrinkers` (or `brew upgrade`) picks up new releases. The same first-launch Gatekeeper warning applies — the cask prints the Open Anyway step (or the `xattr` alternative) when it finishes installing.

### Build from source

**Requirements:** the macOS 27 SDK — Xcode 27, or the macOS 27 Command Line Tools (`xcode-select --install`). No Apple Developer account, no payment. The built app runs on macOS 13 or later; replacing originals in Photos needs macOS 27.

```bash
git clone https://github.com/anthony-rm/shrinkers.git
cd shrinkers
./scripts/build_swift_app.sh --launch
```

That builds a universal `dist/Shrinkers.app` (Apple Silicon + Intel) and opens it; the script ad-hoc signs it and needs no Apple Developer account.

Want to see it without touching your library?

```bash
dist/Shrinkers.app/Contents/MacOS/Shrinkers --demo
dist/Shrinkers.app/Contents/MacOS/Shrinkers --demo-focused-preview
dist/Shrinkers.app/Contents/MacOS/Shrinkers --demo-preview
```

`--demo` runs a generated in-memory library; `--demo-onboarding`, `--demo-history`, `--demo-settings`, `--demo-disclosure`, `--demo-delete`, `--demo-live`, `--demo-preview-photo` and `--demo-compress` cover the other screens, and `--demo-snapshot <dir>` renders them to PNGs without a display.

## Build, test, verify

```bash
./scripts/verify_swift.sh               # module boundaries + build + full test suite
./scripts/build_swift_app.sh            # dist/Shrinkers.app, ad-hoc signed
./scripts/build_swift_app.sh --launch   # build + smoke-launch
```

The test suite runs with Swift Testing on the Command Line Tools (186 tests, 34 suites) and covers scan reports and savings estimates, presets and encoding overrides, selection rules, scan cache and progress, the fail-closed replacement pipeline, metadata verification, verification rules, video trimming, Live Photo flows, focused preview and undo, preview navigation, bulk selection and deletion, the encode pipeline, photo and video downscaling, parallel compressions, machine capability gating, folder sources, and the read-only Photos database facts and metadata. CI runs the same verify script and builds the app on the `xcode-27` runner.

Releases follow [docs/RELEASING.md](docs/RELEASING.md): bump both version strings in `scripts/build_swift_app.sh`, add notes under `docs/releases/`, then run `./scripts/release.sh X.Y.Z` (or `--dry-run` to preview). It tags, publishes the GitHub release, and updates the Lightfast Homebrew tap.

## How it's built

Four SwiftPM targets with boundaries enforced by `scripts/verify_swift.sh`:

- **`Sources/ShrinkersCore`** — pure Foundation. `AssetSnapshot`, `ScanReport`, `SavingsEstimator`, `Preset`, `SelectionRules`, `ScanCache`, `ReplacementPipeline` (prepare → preview → replace, undo backups, history), `VerificationRules`, `MetadataVerification`, Live Photo plans, `VideoDownscale`, `PhotoDownscale`, `MachineCapabilities`, and `ShrinkersFlow` — the entire UI state machine as one testable `ObservableObject`. Every rule is unit-tested without a photo library.
- **`Sources/ShrinkersPhotoKit`** — the only code that imports Photos: the library adapter, original exporter, replacement service (import copy, metadata read-back, iCloud sync gate), read-only Photos database facts and metadata, and the preview media loader.
- **`Sources/ShrinkersEncode`** — AVFoundation + ImageIO: media probe, video and photo transcoders, Live Photo encoder, folder source.
- **`Sources/ShrinkersApp`** — the SwiftUI shell: report workspace with preview stage, before/after comparison, batch preview, history, settings, edited-item disclosure, onboarding, keyboard bridge, localized resources, and the `--demo` library.

Data lives in `~/Library/Application Support/Shrinkers/` (history, session, prepared runs, backups). Nothing is uploaded anywhere.

More reading: [product intent](docs/intent/shrinkers-intent.md), [v1 implementation notes](docs/specs/v1-implementation-notes.md).

## Contributing

Shrinkers is a small, friendly project and contributions are very welcome — code, translations, bug reports, screenshots, docs, or just trying it on your library and telling us what felt awkward.

Good first contributions:

- **Translations:** add or improve a `Sources/ShrinkersApp/Resources/*.lproj/Localizable.strings` file.
- **Bug reports:** tell us macOS version, what you expected, what happened, and (if possible) the demo-mode reproduction.
- **UX polish:** preview interactions, keyboard flow, accessibility, empty states.
- **Tests:** verification edge cases, Live Photo paths, encoding scenarios, session and history behavior.

Before opening a PR, run `./scripts/verify_swift.sh` and keep module boundaries intact (`ShrinkersCore` imports only Foundation; only `ShrinkersPhotoKit` imports Photos; only `ShrinkersEncode` imports AVFoundation/ImageIO). Read [CONTRIBUTING.md](CONTRIBUTING.md) for the house rules, then open an issue or a pull request. If you have a big idea, start a discussion/issue first so we can shape it together.

## License

[MIT](LICENSE) © 2026 the Shrinkers authors.
