# Shrinkers

**Keep every photo and video, at a fraction of the space.**

Shrinkers is a free, open-source macOS app that finds what is taking room in
your iCloud Photos library and makes smaller copies of the files you choose to
keep. It scans on your Mac, compresses on your Mac, checks every copy before
anything is removed, and lets Apple Photos move the originals to Recently
Deleted. Nothing is uploaded anywhere.

Status: pre-alpha. Product intent and scope: `docs/intent/shrinkers-intent.md`.

## Why

iPhones record video at a bitrate the picture doesn't need, so iCloud fills up
with files far larger than they have to be. The usual answers are paying for
more storage or deleting memories. Shrinkers is the third option: re-encode
the media you keep into smaller copies (HEVC video, still HEIC/JPEG) and
replace the oversized originals.

## Principles

- **Your media stays on your Mac.** No account, no server, no telemetry, no
  ads. No network code beyond the update check.
- **Nothing is removed until its replacement is verified.** The smaller copy
  is written, checked and readable first; if any check fails, the original
  stays.
- **Photos does the deleting.** Originals go through Apple Photos, so they
  land in Recently Deleted with 30-day recovery.
- **You choose every file.** The scan only measures. Kept is the default.
- **Free and open source.** MIT licensed.

## Install

No builds yet.

## License

MIT
