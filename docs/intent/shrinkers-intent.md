# Shrinkers — product intent

Open-source, local-only replacement for *Cloud Media Shrinker* (closed source,
$14.99 one-time, macOS/iOS). Reference: cloudmediashrinker.com public pages
read 2026-12-21 (version 1.2.5, "What's coming", "Help", "Privacy"). Feature
names below describe capability, not the competitor's implementation.

## Problem

iCloud Photos fills up with large files: iPhone videos recorded at a bitrate
the picture does not need, burst photos, Live Photos, screenshots. Users either
pay for more iCloud storage or delete media. Most of those files can be
re-encoded much smaller with no visible loss, but doing it by hand is tedious
and risky: it is easy to lose capture dates, locations, albums, or the
original before the copy is safe.

## Who it is for

A Mac user with an iCloud Photos library (and optionally Google Drive for
desktop folders) who wants to reclaim storage without losing items, and who
cares that a tool with access to every photo is auditable.

## Product promise

"Scan for free. See exactly what you would save. Choose what to shrink.
Every smaller copy is verified before the original goes to Recently Deleted."

## v1 scope (macOS)

### 1. Scan — read-only report

- Enumerate the Photos library via PhotoKit; report total size and estimated
  savings per preset, broken out by videos, photos, Live Photos.
- Read sizes without downloading iCloud-only originals where possible (read
  the library database's local size records over a read-only connection, as
  Keepers already does — the most fragile piece, worth a spike first).
- Compare presets (Max, Balanced, Keep 4K) against the same library.
- Nothing is downloaded, changed, moved or uploaded for a scan.

### 2. Find and select

- Sort by size (largest first); filter by media type, album, favorites, date
  range, minimum file size.
- Auto-select: pick items over a chosen threshold (e.g. 25/50 MB), plus
  "likely to shrink" filtering for very short clips and already-small files.
- Secondary source: folders synced locally, including Google Drive for
  desktop. No Google account connection — treat them as plain folders.

### 3. Review

- Two views: **Scroll** (list/grid, select many) and **Swipe** (one media item
  at a time: play, then keep or compress). Swipe decisions can resume later.
- Item card shows current size, preset, estimated result, and why a file is
  skipped when it is.
- Presets: **Keep 4K** (high quality HEVC, near-original), **Balanced**,
  **Max** (smallest). Default suggestion: Keep 4K for 4K video.

### 4. Compress — on-device

- Video → HEVC (VideoToolbox/AVFoundation), lower bitrate, same resolution
  and duration, framing/crop preserved, spatial/audio kept as feasible.
- Photos: HEIC or JPEG output choice, or keep each photo's original format;
  optional HEIC downsizing (v1.1); never touch Motion Photos or malformed
  JPEGs (incomplete, multi-image).
- Live Photos: optional still-photo-only savings path; otherwise skipped.
- Metadata carried to the copy: capture date, location, duration, favorite
  state, album membership, title/caption/keywords (via Photos automation or
  PhotoKit as available). Missing a metadata field blocks replacement, not
  just warns.
- Sequential by default; concurrency settings later.

### 5. Replace — fail-closed

For each compressed item:

1. Copy written to a staging location on the same volume.
2. Verify: file exists and is smaller; decodes fully; duration within
   tolerance; pixel dimensions equal; framing checked.
3. Copy uploaded to iCloud if the original is an iCloud Photos item, and
   confirmed.
4. Replace in Photos (import copy as new asset or use the supported replace
   path), preserving Date/Location/Albums/favorite/caption/keywords; only when
   the new asset reads back correctly does the original go to Recently
   Deleted.
5. Any failure at any step: keep the original, mark the item failed with a
   readable reason, let the rest of the queue continue unless the failure is
   systemic.

- Edited items: disclose before queue start that replacing removes the
  unedited original and Photos' revert ability; require explicit confirmation.
- History: append-only log of every compress and delete (sizes before/after,
  percent saved, reason kept). Shown in-app; savings exclude items deleted
  outright.

### 6. Safety and privacy

- All processing local; no accounts, ads, or analytics SDKs.
- Network: only an opt-out update check (GitHub Releases).
- No direct library writes. Deletions only through Photos.

## Non-goals for v1

- iPhone/iPad apps, Windows.
- Google Drive API integration (local synced folders only).
- Cross-device sync of history or settings.
- Non-Photos replacement without a verified copy.
- Editing, cropping, filters, or upscaling media.
- Matching the competitor's paid tiers or licensing.

## Later candidates (from the competitor's roadmap, worth considering)

- Cleanup of large Messages attachments (read a copy of the Messages DB;
  delete only through Messages).
- Duplicate/blurry/quality review to help choose what to keep.
- Backup/transfer of originals to an external drive or NAS.
- HEIC resizing without pixel-dimension change (full-resolution keep).

## Open questions

- Replacement mechanism: does Photos preserve an edited asset's metadata when
  a new asset replaces it, or must the app write metadata back through
  AppleScript/Photos UI? (Spike.)
- Does PhotoKit expose other-size media (photo vs video) enough to estimate
  savings per preset before encoding? (Spike.)
- macOS floor: Keepers is macOS 13+; check that the HEVC encoder settings and
  PhotoKit replace paths needed are available at the chosen floor.
- Where the compressor runs (in-process VideoToolbox vs AVAssetExportSession /
  AVAssetReader-Writer) to preserve exact framing and metadata.
