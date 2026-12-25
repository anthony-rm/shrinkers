# Contributing to Shrinkers

Thanks for wanting to help. Shrinkers is free, open source, and deliberately careful with your library.

## Ground rules

1. **Never write to the Photos library directly.** Originals leave only through Photos (`PHAssetChangeRequest.deleteAssets` → Recently Deleted), and only after every gate has passed. Folder sources move originals to the Trash.
2. **Verify before replace, fail-closed.** A replacement is accepted only when the copy exists, is strictly smaller, decodes, keeps the expected dimensions and duration, and preserves audio presence. Any failed check keeps the original.
3. **Never delete an original whose copy lives only in iCloud.** Confirm the copy is synced first, or keep the original.
4. **Disclose edited items before replacement.** Removing an edited original also removes the unedited version and Photos' revert ability; the queue must stop for explicit confirmation.
5. **Run the verifier before opening a PR:** `./scripts/verify_swift.sh` (module boundaries, no-network and localization gates + build + tests). CI runs the same script.
6. **Module boundaries are real:** `ShrinkersCore` imports only Foundation; only `ShrinkersPhotoKit` may import Photos; only `ShrinkersEncode` may import AVFoundation/ImageIO; `ShrinkersApp` reaches the library through Core's seams. `verify_swift.sh` enforces this.
7. **No uploads, no accounts, no analytics, no update check.** Compression is on-device; `verify_swift.sh` fails if network APIs appear in `Sources/`.
8. **Scan is read-only.** Estimates are labelled as estimates until a file is actually compressed.
9. **Warn when this Mac can't run a feature.** Use `MachineCapabilities`; surface the reason in the UI and disable the action instead of letting the flow fail at the end.

## Development setup

```bash
git clone https://github.com/anthony-rm/shrinkers.git
cd shrinkers
./scripts/verify_swift.sh
./scripts/build_swift_app.sh --launch
```

Requirements: the macOS 27 SDK — Xcode 27, or the macOS 27 Command Line Tools (`xcode-select --install`). The app deploys to macOS 13 and warns when a feature is unavailable there; CI runs on the `xcode-27` runner. Tests use Swift Testing (not XCTest) because the CLT ships no XCTest.

The app has a built-in demo library so you can work on UI without sharing or touching real photos:

```bash
dist/Shrinkers.app/Contents/MacOS/Shrinkers --demo
dist/Shrinkers.app/Contents/MacOS/Shrinkers --demo-compress
dist/Shrinkers.app/Contents/MacOS/Shrinkers --demo-compare
```

`--demo-onboarding`, `--demo-history`, `--demo-settings`, `--demo-disclosure`, `--demo-delete`, `--demo-live`, `--demo-compress`, `--demo-compare`, `--demo-keep`, `--demo-commit` and `--demo-side-by-side` make repeatable manual checks and screenshots possible. `--demo-snapshot=<dir>` renders the demo screens to PNGs without touching Photos.

## Pull requests

- One logical change per PR; include a test when behavior changes.
- If UI changes, mention before/after behavior and attach a screenshot or short recording if useful.
- For translations, edit the matching `Sources/ShrinkersApp/Resources/<lang>.lproj/Localizable.strings` and run `./scripts/build_swift_app.sh` (the build copies `.lproj` folders into the app bundle).

## Ideas and bugs

Open an issue with:

- macOS version and whether you're on the released app, a built `dist/Shrinkers.app`, or `--demo`.
- Steps to reproduce, expected, actual.
- Screenshots/screen recordings if visual. Please do not attach anything from your real photo library.

## License

By contributing, you agree your contributions are licensed under the MIT License.
