#!/bin/bash
# `preview` of a dynamic HEIC over the frame limit must fail without writing the output file.
#
# usage: Scripts/check-preview-frame-limit.sh [path-to-wallspan]
set -uo pipefail

BIN="${1:-.build/debug/wallspan}"
[ -x "$BIN" ] || { echo "not executable: $BIN" >&2; exit 1; }
BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
export CFFIXED_USER_HOME="$SCRATCH" HOME="$SCRATCH"

FIXTURE="$SCRATCH/over-limit.heic"
OUT="$SCRATCH/out.png"
FRAMES=33

cat > "$SCRATCH/make-fixture.swift" <<'SWIFT'
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
let frames = Int(CommandLine.arguments[2])!

let md = CGImageMetadataCreateMutable()
CGImageMetadataRegisterNamespaceForPrefix(
    md, "http://ns.apple.com/namespace/1.0/" as CFString, "apple_desktop" as CFString, nil)
CGImageMetadataSetValueWithPath(md, nil, "apple_desktop:h24" as CFString, "YnBsaXN0MDDSAQIDBFFsUWQQABAB" as CFString)

let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
let image = ctx.makeImage()!

let dest = CGImageDestinationCreateWithURL(url, UTType.heic.identifier as CFString, frames, nil)!
for i in 0..<frames {
    if i == 0 { CGImageDestinationAddImageAndMetadata(dest, image, md, nil) }
    else { CGImageDestinationAddImage(dest, image, nil) }
}
guard CGImageDestinationFinalize(dest) else { fatalError("could not write fixture") }
SWIFT

if ! swift "$SCRATCH/make-fixture.swift" "$FIXTURE" "$FRAMES" 2>"$SCRATCH/swift.err"; then
    echo "  FAIL      could not build the $FRAMES-frame fixture"
    sed 's/^/            /' "$SCRATCH/swift.err" | head -5
    exit 1
fi

err="$("$BIN" preview "$FIXTURE" -o "$OUT" 2>&1 >/dev/null)"; rc=$?
fails=0
check() {
    if [ "$2" = 0 ]; then echo "  ok        $1"; else echo "  FAIL      $1"; fails=$((fails + 1)); fi
}
[ "$rc" -ne 0 ];                       check "exits non-zero (exit $rc)" $?
printf '%s' "$err" | grep -q 'too many frames'; check "stderr says too many frames" $?
[ ! -e "$OUT" ];                       check "output file was not written" $?

if [ "$fails" -ne 0 ]; then
    printf '%s\n' "$err" | head -5 | sed 's/^/            /'
    exit 1
fi
echo "preview frame limit ok"
