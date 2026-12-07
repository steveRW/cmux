#!/usr/bin/env bash
# Independent Swift startup boundary probe; never launch or replace cmux.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
test "$(git -C "$root/ghostty" rev-parse HEAD)" = ef4f1570d62117ebc51e3b0f07ad4f34032267b6
arch="$(uname -m)"
archive="$(python3 "$root/scripts/native-host-probe/select_archive.py" "$root/GhosttyKit.xcframework" "$arch")"
xcrun lipo "$archive" -verify_arch "$arch"
stage="$(mktemp -d "${TMPDIR:-/tmp}/cmux-native-interop.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/module" "$stage/home" "$stage/work"
ln -s "$root/ghostty/include/ghostty.h" "$stage/module/ghostty.h"
printf '%s\n' 'module GhosttyKit [system] { header "ghostty.h" export * }' > "$stage/module/module.modulemap"
echo "=== Compile actual Swift interop and pinned native engine ==="
xcrun swiftc -swift-version 6 -parse-as-library -target "$arch-apple-macos14.0" \
  -I "$stage/module" \
  "$root/Packages/macOS/CmuxTerminalCore/Sources/CmuxTerminalCore/Interop/GhosttyRuntimeCInterop.swift" \
  "$root/scripts/native-host-probe/HostedInteropProbe.swift" \
  -Xlinker "$archive" \
  -framework AppKit -framework Metal -framework QuartzCore -framework IOSurface \
  -framework UniformTypeIdentifiers -framework Carbon -framework CoreText \
  -framework CoreGraphics -framework IOKit -framework Security -framework SystemConfiguration \
  -lc++ -lz -liconv -o "$stage/InteropProbe"
codesign --force --sign - "$stage/InteropProbe"
codesign --verify --strict "$stage/InteropProbe"
python3 -u - "$stage/InteropProbe" "$stage" "$root/Resources" <<'PY'
import pathlib, subprocess, sys
stage, resources = map(pathlib.Path, sys.argv[2:4])
base = dict(HOME=str(stage/"home"), ZDOTDIR=str(stage/"home"),
            XDG_CONFIG_HOME=str(stage/"home"/"config"),
            XDG_DATA_HOME=str(stage/"home"/"data"),
            XDG_STATE_HOME=str(stage/"home"/"state"),
            XDG_CACHE_HOME=str(stage/"home"/"cache"),
            SHELL="/bin/sh", PATH="/usr/bin:/bin:/usr/sbin:/sbin",
            LANG="en_US.UTF-8", LC_NUMERIC="C", NO_COLOR="fixture-sentinel",
            GHOSTTY_RESOURCES_DIR=str(resources/"ghostty"),
            CMUX_NATIVE_INTEROP_RESOURCES=str(resources), GHOSTTY_LOG="stderr")
cases = [
    ("hosted", {}, ["+version"]),
    ("wrong-resource", {}, []),
    ("wrong-numeric", {"LC_NUMERIC":"de_DE.UTF-8"}, []),
    ("late", {}, []),
]
passed = 0
for mode, overrides, argv in cases:
    print("=== Swift interop case:", mode, "===")
    try:
        result = subprocess.run([sys.argv[1], *argv], cwd=stage/"work",
            env=dict(base, CMUX_NATIVE_INTEROP_CASE=mode, **overrides), timeout=45,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout, end="")
        passed += result.returncode == 0 and f"RESULT: PASS {mode}" in result.stdout.splitlines()
    except subprocess.TimeoutExpired:
        print("FAIL Swift interop case timed out")
print(f"SWIFT INTEROP MATRIX: {passed}/{len(cases)} cases passed")
sys.exit(0 if passed == len(cases) else 1)
PY
