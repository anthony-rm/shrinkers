## What changed

## Why

## Checklist
- [ ] `./scripts/verify_swift.sh` passes
- [ ] Module boundaries intact (`ShrinkersCore` is Foundation-only; only `ShrinkersPhotoKit` imports Photos; only `ShrinkersEncode` imports AVFoundation/ImageIO)
- [ ] No real library data committed
- [ ] Safety contract intact: verify before replace, fail-closed, iCloud sync gate, edited-item disclosure, Photos performs deletions
