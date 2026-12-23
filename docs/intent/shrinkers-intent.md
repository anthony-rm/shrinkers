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
- Compare presets (Smallest files, Balanced, High quality) against the same library.
- Nothing is downloaded, changed, moved or uploaded for a scan.

### 2. Find and select

- Sort by size (largest first); filter by media type, album, favorites, date
  range, minimum file size.
- Selection is explicit: nothing is selected when a scan opens. An optional
  threshold can still select items over a cutoff when set programmatically,
  alongside "likely to shrink" filtering for very short clips and already-small
  files.
- Secondary source: folders synced locally, including Google Drive for
  desktop. No Google account connection — treat them as plain folders.

### 3. Review

- One review view: a largest-first list with a live preview stage; tick items
  to select many, or click a row to preview it. Review choices resume later.
- Item card shows current size, preset, estimated result, and why a file is
  skipped when it is.
- Presets: **High quality** (HEVC near-original bitrate, photo quality 90%),
  **Balanced** (medium bitrate, 80%), **Smallest files** (lowest bitrate,
  65%). All keep original resolution by default; **Smallest files** has an
  explicit optional **Downscale 4K to 1080p** that encodes 4K-and-larger
  videos at 1080p with the matching lower bitrate target.

### 4. Compress — on-device

- Video → HEVC (VideoToolbox/AVFoundation), lower bitrate, same resolution
  and duration by default (Smallest files can opt into 4K→1080p), framing/
  crop preserved; audio kept (AAC passed through, other audio re-encoded to
  AAC preserving sample rate and mono/stereo channels where supported).
- Photos: HEIC or JPEG output choice, or keep each photo's original format;
  optional HEIC downsizing (v1.1); never touch Motion Photos or malformed
  JPEGs (incomplete, multi-image).
- Live Photos (unedited): handled explicitly from the main-window preview,
  never implicitly. **Convert to Still** keeps a photo (or the chosen frame)
  and drops the motion clip; **Compress Live Photo** re-encodes the still and
  the paired motion clip, preserving the Live Photo pairing metadata. The
  sheet lets the user choose the original full-resolution still or scrub the
  motion clip and use its current frame as the still (limited to the motion
  clip's resolution, shown in the verified facts). Edited Live Photos are
  skipped. Replacement is still fail-closed and keeps a backup of both files
  for undo.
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
- Network: none — no uploads, no update check, no telemetry.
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
