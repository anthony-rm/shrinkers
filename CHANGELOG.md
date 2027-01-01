# Changelog

Notable changes to Shrinkers, newest first. Versions are SemVer; every release also has notes on GitHub Releases.

## [Unreleased]

### Added

- **Fast mode (opt-in):** Compression Settings has an off-by-default Fast mode behind a warning and a confirmation alert. In fast mode a compression keeps running when you select another item (finished copies show as "To verify"), **Compress all** in the report bar queues every remaining compressible item, and every Replace action (stage, full screen, bottom bar) moves all compressed originals in one run without per-item Replace marks. Copies are still verified automatically, edited items are still disclosed first, Keep still discards a copy, and encoding stays one item at a time.

## [0.3.1] - 2027-01-01

### Fixed

- **Estimated savings no longer truncates in longer locales:** the shrinkable-count label no longer shares the value's row, so the 44 pt savings figure keeps the full card width and shows completely at the default window size ("~ 86…" in French is gone).
- **The post-commit notice no longer hides the focused item's title and sizes or the bottom bar:** it floats over the stage preview with clicks passing through, and still dismisses itself after 3.5 s.

## [0.3.0] - 2026-12-26

### Added

- **macOS 27 capability gate:** the UI names features this Mac cannot run (Photos replacement before macOS 27), disables them with the reason, and the flow refuses defensively; folder sources are unaffected.
- **No repeated suggestions:** Kept items now leave the suggested savings, the "could shrink" count and the kind cards, and Keep memory persists for folder sources too; a compressed copy that comes out no smaller than its original keeps the original and joins the same persistent memory, so it is no longer suggested on later scans or sessions.
- **Native PhotoKit captions and keywords** on macOS 27, carried over on replacement.
- **Optional 12 MP photo downscaling** for the Smallest files preset.
- **Video trimming** in the focused stage before replacement, with a boundary-frame preview while dragging trim handles; trimming flows through encoding and verification.
- **Persistent Keep memory:** a Keep is remembered per asset across scans, sessions and presets; kept items leave the list until **Show kept** is on, where they can be un-kept.
- **Full-screen comparison:** ⇧⌘F (or the expand button on the comparison) puts the main window into real macOS full screen with the comparison edge to edge and floating Compress, Keep, Replace and previous/next controls; Esc or Close returns to the report on the same item.
- **Comparison layout setting:** Compression Settings offers **Moving bar** (default: a draggable centre bar wipes between original and copy) or **Side by side** (two equal panes).
- Lightfast suite identity: the About panel credits Lightfast, and Help has a Lightfast menu linking to Keepers, Shrinkers and the suite on GitHub.

### Changed

- **Liquid Glass controls on macOS 26+:** buttons, cards, bars and pills now actually use the Liquid Glass styles (a compile-time guard tested the Swift language version, which is 5 for this package, so every control silently fell back to the pre-26 bordered/material look); glass buttons are capsules like the glass pills and bars, and every card, inset surface, preview and bar shares one corner scale (`GlassCorners`).
- **Primary buttons match the glass controls:** Compress, Replace, Stop, Done and the onboarding scan button use the tinted glass capsule style instead of `.glassProminent`, which rendered plain buttons as small-radius rounded rectangles next to the capsule glass buttons; brand CTAs keep their tint through the style's glass tint.
- **Single-stage review workspace:** the report's left column holds the savings panel, kind filter cards and the largest-items list at one shared width, with a focused stage beside it. Compress stages a verified copy for the focused item, Replace marks it, and the bottom-bar commit replaces every marked item at once (checkpoint: keep reviewing and commit again). A compressed copy stays cached across focus moves until **Keep** discards it (or a commit consumes it, or a rescan or source switch invalidates it); changing the preset, photo format or compression overrides keeps cached copies and Replace marks, and marks cached copies stale so Compress can re-encode them with the new settings. Keep marks survive everything.
- Photo format moved from the report toolbar into Compression Settings.
- Start-screen reassurance copy now says "Nothing changes until you replace."
- CI runs on the Xcode 27 runner.
- New app icon: a large photo print and a smaller copy of the same picture with an inward-chevron compress seal on a teal squircle tile — part of the shared Lightfast icon family with Keepers.

### Removed

- Batch Preview screen, per-item "Preview Compressed", bulk selection (All / None / Invert and ⌘A/⇧⌘A/⌥⌘A), "Keep all / Replace all remaining" and the post-run summary screen.
- "Replace without preview" and "Parallel compressions" settings, and `PreparedRun.json`.
- Two-finger trackpad swipe navigation between items (arrows and clicks still move focus).

### Fixed

- Onboarding no longer looks preselected at launch: the screen waits for the access answer before painting its buttons, so under Full Keyboard Access the first button no longer takes the window's initial focus (a blue ring that then faded out with the departing onboarding on a returning launch).

## [0.2.0] - 2026-12-23

### Added

- **High quality by default:** the app starts on the High quality preset and keeps each photo's original format (HEIC stays HEIC, JPEG stays JPEG).
- **Higher-quality video overrides:** the custom Video bitrate slider now goes up to 0.12 bits/px/frame for larger, higher-quality copies.
- **Legacy media support:** old AVI clips with low-rate PCM audio (8 kHz stereo, 22.05 kHz mono) encode to HEVC/AAC, and Samsung motion-photo/panorama JPEGs carrying SEFT trailers are accepted.
- **Stable preview controls:** the report preview's video control bar is a persistent transport bar that stays visible while scrubbing.
- **Faster incremental rescans:** cached items no longer look changed because of JSON date-precision drift.

## [0.1.0] - 2026-12-22

### Added

- **Read-only scan** of a Photos library (PhotoKit, hidden items included) or a plain folder; the last scan is cached and rescans read only new or modified items.
- **Three presets** — High quality, Balanced, Smallest files — with estimated savings by Videos, Photos and Live Photos; original dimensions by default, opt-in 4K → 1080p for Smallest files.
- **Preview before anything changes:** verified copy encoded into staging, before/after comparison with draggable wipe, zoom/100% and Difference view for photos.
- **Live Photos on your terms:** Convert to Still or Compress Live Photo while keeping it a Live Photo.
- **Batch compress, then review** the queue item by item with keyboard navigation and full-screen preview.
- **Fail-closed verification:** the copy must exist, be strictly smaller, decode fully, keep expected dimensions, duration within 0.25 s and audio presence.
- **Safe replacement:** metadata carried over and read back; original live-rechecked; copy confirmed synced on iCloud Photos (macOS 27+); Photos moves the original to Recently Deleted. Edited items require explicit disclosure.
- **History and undo:** every replacement is logged with sizes and saved space; undo while the original backup is kept (30 days, up to 5 GB).
- **Delete unwanted items** to Recently Deleted (Photos) or Trash (folders), with freed space stated in the confirmation.
- **Power-user controls:** codec HEVC/H.264, custom bits per pixel per frame, keyframe interval, audio bitrate, photo quality, replace-without-preview.
- **Native and private:** SwiftUI, light/dark mode, keyboard flow, VoiceOver, six languages; no accounts, telemetry or network code.
- MIT licensed.
