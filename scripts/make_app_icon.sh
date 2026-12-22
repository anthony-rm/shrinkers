#!/usr/bin/env bash
# Generate Shrinkers.app's icon with CoreGraphics, then pack it with iconutil.
#
# No design dependencies and no committed binaries: the script is the
# reproducible source of the .icns.
#
# Usage: scripts/make_app_icon.sh [output.icns]
set -euo pipefail

OUT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)/dist/AppIcon.icns}"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
ICONSET="${TMP}/AppIcon.iconset"
mkdir -p "${ICONSET}"

cat > "${TMP}/render.swift" <<'EOF'
import CoreGraphics
import ImageIO
import Foundation

let args = CommandLine.arguments
let outPath = args[1]
let pixels = Int(args[2])!

let ctx = CGContext(
    data: nil, width: pixels, height: pixels,
    bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
)!

// Deep teal: savings, not Photos blue.
let background = CGColor(red: 0.08, green: 0.52, blue: 0.42, alpha: 1)
ctx.setFillColor(background)
ctx.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))

let s = CGFloat(pixels)
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                       cornerWidth: r, cornerHeight: r, transform: nil))
}

// The original frame: a white rounded outline.
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.setLineWidth(s * 0.05)
rounded(s * 0.13, s * 0.13, s * 0.74, s * 0.74, s * 0.15)
ctx.drawPath(using: .stroke)

// The smaller copy inside it: the same frame, shrunk.
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
rounded(s * 0.32, s * 0.32, s * 0.36, s * 0.36, s * 0.08)
ctx.fillPath()

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: outPath) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
EOF

# iconutil's iconset convention: icon_<points>x<points>[@2x].png, where @2x
# files carry 2× pixels for their point size.
render() {  # points pixels name
  swift "${TMP}/render.swift" "${ICONSET}/$3" "$2"
}

render 16   16   icon_16x16.png
render 16   32   icon_16x16@2x.png
render 32   32   icon_32x32.png
render 32   64   icon_32x32@2x.png
render 128  128  icon_128x128.png
render 128  256  icon_128x128@2x.png
render 256  256  icon_256x256.png
render 256  512  icon_256x256@2x.png
render 512  512  icon_512x512.png
render 512  1024 icon_512x512@2x.png

mkdir -p "$(dirname "${OUT}")"
iconutil -c icns "${ICONSET}" -o "${OUT}"
echo "Wrote ${OUT}"
