#!/bin/bash
# A dynamic render's peak RSS stays within its estimate, and the estimate within the stated limit.
#
# usage: Scripts/check-dynamic-memory.sh [path-to-wallspan]
set -uo pipefail

BIN="${1:-.build/debug/wallspan}"
[ -x "$BIN" ] || { echo "not executable: $BIN" >&2; exit 1; }
BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"
README="$(cd "$(dirname "$0")/.." && pwd)/README.md"

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
FX="$SCRATCH/fx"; mkdir -p "$FX"

fails=0
ok()   { echo "  ok        $*"; }
fail() { echo "  FAIL      $*"; fails=$((fails + 1)); }
mib()  { echo $(($1 / 1048576)); }

cat > "$SCRATCH/fixture.swift" <<'SWIFT'
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let args = CommandLine.arguments

// gen OUT FRAMES SIDE: noise frames, each with its own red level; frame 0 carries h24.
func gen(_ out: String, _ frames: Int, _ side: Int) {
    var rng: UInt64 = 0x9E3779B97F4A7C15
    func next() -> UInt8 { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return UInt8(truncatingIfNeeded: rng) }
    let tileSide = 256
    var tile = [UInt8](repeating: 0, count: tileSide * tileSide * 2)
    for i in 0..<tile.count { tile[i] = next() }
    let md = CGImageMetadataCreateMutable()
    CGImageMetadataRegisterNamespaceForPrefix(
        md, "http://ns.apple.com/namespace/1.0/" as CFString, "apple_desktop" as CFString, nil)
    CGImageMetadataSetValueWithPath(
        md, nil, "apple_desktop:h24" as CFString, "YnBsaXN0MDDSAQIDBFFsUWQQABAB" as CFString)
    let dest = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: out) as CFURL, UTType.heic.identifier as CFString, frames, nil)!
    let step = 240 / frames
    for f in 0..<frames {
        autoreleasepool {
            let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                bytesPerRow: side * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
            let red = UInt8(f * step)
            for y in 0..<side {
                for x in 0..<side {
                    let o = (y * side + x) * 4
                    let t = (((y + f * 37) % tileSide) * tileSide + (x + f * 53) % tileSide) * 2
                    p[o] = red; p[o + 1] = tile[t]; p[o + 2] = tile[t + 1]; p[o + 3] = 255
                }
            }
            let image = ctx.makeImage()!
            if f == 0 {
                CGImageDestinationAddImageAndMetadata(dest, image, md, nil)
                return
            }
            let data = CFDataCreateMutable(nil, 0)!
            let one = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(one, image, nil)
            precondition(CGImageDestinationFinalize(one))
            CGImageDestinationAddImageFromSource(dest, CGImageSourceCreateWithData(data, nil)!, 0, nil)
        }
    }
    precondition(CGImageDestinationFinalize(dest), "finalize")
}

// verify FILE FRAMES W H: frame count, frame size, h24 on frame 0, red levels strictly rising.
func verify(_ file: String, _ frames: Int, _ w: Int, _ h: Int) -> Bool {
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil) else {
        print("unreadable"); return false
    }
    let n = CGImageSourceGetCount(s)
    var sizeOK = n > 0
    for i in 0..<n {
        let p = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any]
        if p?[kCGImagePropertyPixelWidth] as? Int != w || p?[kCGImagePropertyPixelHeight] as? Int != h { sizeOK = false }
    }
    let md = CGImageSourceCopyMetadataAtIndex(s, 0, nil)
    let h24 = md.flatMap { CGImageMetadataCopyTagWithPath($0, nil, "apple_desktop:h24" as CFString) } != nil
    var reds: [Int] = []
    for i in 0..<n {
        guard let img = CGImageSourceCreateThumbnailAtIndex(s, i, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64,
        ] as CFDictionary) else { print("undecodable frame \(i)"); return false }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        reds.append(Int(px[0]))
    }
    let ordered = zip(reds, reds.dropFirst()).allSatisfy { $0 < $1 }
    print("frames=\(n) size=\(w)x\(h) h24=\(h24) ordered=\(ordered)")
    return n == frames && sizeOK && h24 && ordered
}

switch args[1] {
case "gen": gen(args[2], Int(args[3])!, Int(args[4])!)
case "verify": exit(verify(args[2], Int(args[3])!, Int(args[4])!, Int(args[5])!) ? 0 : 1)
default: exit(2)
}
SWIFT

# A job for `_render-dynamic`: SOURCE FRAMES DEST BACKING_W BACKING_H SCALE NATIVE_W NATIVE_H COUNT INDEX BUILD
cat > "$SCRATCH/job.py" <<'PY'
import base64, json, os, plistlib, sys
src, frames, dest, bw, bh, scale, nw, nh, count, index, build = sys.argv[1:]
frames, bw, bh, scale, nw, nh, count, index = map(int, (frames, bw, bh, scale, nw, nh, count, index))
st = os.stat(src)
w, h = bw // scale, bh // scale
entries = [{
    "display": {"id": i + 1, "name": f"D{i}", "frame": [[i * w, 0], [w, h]], "scale": scale,
                "nativePixelSize": [nw, nh]},
    "placement": {"uuid": f"u{i}", "name": f"D{i}", "originMM": [i * w, 0], "sizeMM": [w, h]},
} for i in range(count)]
tags = plistlib.dumps({"h24": "YnBsaXN0MDDSAQIDBFFsUWQQABAB"}, fmt=plistlib.FMT_BINARY)
print(json.dumps({
    "source": src, "sourceSize": st.st_size, "sourceMTime": st.st_mtime, "frameCount": frames,
    "tags": base64.b64encode(tags).decode(), "entries": entries, "displayUUID": f"u{index}",
    "decodeTarget": [w * count * scale, h * scale], "destination": dest, "build": build,
}))
PY

echo "fixtures:"
if ! swiftc -O -o "$SCRATCH/fixture" "$SCRATCH/fixture.swift" 2>"$SCRATCH/swiftc.err"; then
    fail "could not build the fixture tool"; sed 's/^/            /' "$SCRATCH/swiftc.err" | head -5; exit 1
fi
"$SCRATCH/fixture" gen "$FX/f16.heic" 16 6016 && ok "f16: 16 frames of 6016x6016 ($(mib "$(wc -c < "$FX/f16.heic")") MiB)" || fail "f16"
"$SCRATCH/fixture" gen "$FX/f32.heic" 32 6016 && ok "f32: 32 frames of 6016x6016 ($(mib "$(wc -c < "$FX/f32.heic")") MiB)" || fail "f32"
"$SCRATCH/fixture" gen "$FX/big.heic" 4 12032 && ok "big: 4 frames of 12032x12032 ($(mib "$(wc -c < "$FX/big.heic")") MiB)" || fail "big"
[ "$fails" -eq 0 ] || exit 1

# `time -l` figures, in bytes, from the file `time -o` wrote.
rss_of()  { awk '/maximum resident set size/ {print $1}' "$1"; }
foot_of() { awk '/peak memory footprint/ {print $1}' "$1"; }

echo "CLI dry-run on the attached display:"
LIMIT=""
for run in 1 2 3; do
    home="$SCRATCH/home-$run"; mkdir -p "$home"
    out="$(env HOME="$home" CFFIXED_USER_HOME="$home" /usr/bin/time -l -o "$SCRATCH/time-cli" \
        "$BIN" apply "$FX/f16.heic" --dry-run 2>&1)"; rc=$?
    line="$(printf '%s\n' "$out" | grep 'dynamic HEIC')"
    if [ "$rc" -ne 0 ] || ! [[ "$line" =~ peak\ ([0-9]+)\ MiB,\ estimate\ ([0-9]+)\ MiB\ \(limit\ ([0-9]+)\ MiB\ per\ render\ process\) ]]; then
        fail "run $run: exit $rc, no memory line"; printf '%s\n' "$out" | head -5 | sed 's/^/            /'; continue
    fi
    peak="${BASH_REMATCH[1]}"; est="${BASH_REMATCH[2]}"; LIMIT="${BASH_REMATCH[3]}"
    parent_rss="$(mib "$(rss_of "$SCRATCH/time-cli")")"; parent_foot="$(mib "$(foot_of "$SCRATCH/time-cli")")"
    if [ "$peak" -le "$est" ] && [ "$est" -le "$LIMIT" ] && [[ "$line" == *"16 frames"* ]]; then
        ok "run $run: child peak $peak MiB <= estimate $est MiB <= limit $LIMIT MiB; time -l RSS (largest in the process tree) $parent_rss MiB, parent footprint $parent_foot MiB"
    else
        fail "run $run: $line"
    fi
done

if [ -n "$LIMIT" ] && grep -q "$LIMIT MiB" "$README"; then ok "README states the $LIMIT MiB limit"; else fail "README does not state the limit (${LIMIT:-unknown} MiB)"; fi

# One synthetic child: NAME FIXTURE FRAMES BACKING_W BACKING_H SCALE NATIVE_W NATIVE_H DISPLAYS INDEX
child() {
    local name="$1" fixture="$2" frames="$3" index="${10}"
    local home="$SCRATCH/home-$name-$index" ; mkdir -p "$home"
    local rdir="$home/Library/Application Support/wallspan/rendered/set"; mkdir -p "$rdir"
    local dest="$rdir/screen_u$index.heic"
    python3 "$SCRATCH/job.py" "$FX/$fixture.heic" "$frames" "$dest" "$4" "$5" "$6" "$7" "$8" "$9" "$index" "$BUILD" \
        > "$SCRATCH/job-$name-$index.json" || { fail "$name: could not write the job"; return; }
    local report
    report="$(env HOME="$home" CFFIXED_USER_HOME="$home" /usr/bin/time -l -o "$SCRATCH/time-$name" \
        "$BIN" _render-dynamic < "$SCRATCH/job-$name-$index.json" 2>/dev/null)"; local rc=$?
    local code; code="$(printf '%s' "$report" | python3 -c 'import sys,json;d=json.loads(sys.stdin.read() or "{}");print(d.get("error",{}).get("code",""))' 2>/dev/null)"
    if [ "$rc" -ne 0 ]; then
        if [ "$name" = f32 ] && [ "$code" = unsupported_wallpaper ] && [ ! -e "$dest" ]; then
            ok "$name[$index]: refused by the estimate with unsupported_wallpaper, nothing written"
        else
            fail "$name[$index]: exit $rc: $report"
        fi
        return
    fi
    local peak foot est trss
    peak="$(printf '%s' "$report" | python3 -c 'import sys,json;print(json.load(sys.stdin)["peakRSS"])')"
    foot="$(printf '%s' "$report" | python3 -c 'import sys,json;print(json.load(sys.stdin)["peakFootprint"])')"
    est="$(printf '%s' "$report" | python3 -c 'import sys,json;print(json.load(sys.stdin)["estimate"])')"
    trss="$(rss_of "$SCRATCH/time-$name")"
    local verdict
    verdict="$("$SCRATCH/fixture" verify "$dest" "$frames" 6016 3384)" || { fail "$name[$index]: output wrong: $verdict"; return; }
    if [ "$peak" -le "$est" ] && [ "$trss" -le "$est" ] && [ "$est" -le $((LIMIT * 1048576)) ]; then
        ok "$name[$index]: RSS $(mib "$peak") MiB (time -l $(mib "$trss")), footprint $(mib "$foot") MiB <= estimate $(mib "$est") MiB <= $LIMIT MiB; $verdict"
    else
        fail "$name[$index]: RSS $(mib "$peak") MiB (time -l $(mib "$trss")) vs estimate $(mib "$est") MiB, limit $LIMIT MiB"
    fi
    rm -f "$dest"
}

BUILD="$("$BIN" _render-dynamic --build-id)" || { echo "no build id from $BIN" >&2; exit 1; }
echo "synthetic children, one process each:"
[ -n "$LIMIT" ] || LIMIT=2048
child f16-native f16 16 6016 3384 1 6016 3384 1 0
child f16-scaled f16 16 7680 4320 2 6016 3384 1 0
child f32 f32 32 6016 3384 1 6016 3384 1 0
child big big 4 6016 3384 1 6016 3384 1 0
child f16-two f16 16 6016 3384 1 6016 3384 2 0
child f16-two f16 16 6016 3384 1 6016 3384 2 1

if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed"; exit 1; fi
echo "dynamic memory ok"
