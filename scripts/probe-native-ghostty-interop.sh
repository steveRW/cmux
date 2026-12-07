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
app="$stage/Interop Fixture.app"
mkdir -p "$stage/module" "$stage/home" "$stage/work" "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$app" <<'PLIST'
import pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
(app/"Contents/Info.plist").write_bytes(plistlib.dumps(dict(
    CFBundleIdentifier="com.cmuxterm.app.debug.native-interop-fixture",
    CFBundleName="Interop Fixture", CFBundleExecutable="InteropProbe",
    CFBundlePackageType="APPL", CFBundleVersion="1")))
PLIST
# Prove the no-env-override packaging prerequisite using the same shipped
# resource payload and adjacent terminfo sentinel, in a disposable bundle.
ditto "$root/Resources/ghostty" "$app/Contents/Resources/ghostty"
ditto "$root/Resources/ghostty/terminfo" "$app/Contents/Resources/terminfo"
ln -s "$root/ghostty/include/ghostty.h" "$stage/module/ghostty.h"
printf '%s\n' 'module GhosttyKit [system] { header "ghostty.h" export * }' > "$stage/module/module.modulemap"
locale_c="$root/Packages/macOS/CmuxTerminalCore/Sources/CmuxTerminalLocaleC"
mkdir -p "$stage/locale-module"
ln -s "$locale_c/include/CmuxTerminalLocaleC.h" "$stage/locale-module/CmuxTerminalLocaleC.h"
printf '%s\n' 'module CmuxTerminalLocaleC { header "CmuxTerminalLocaleC.h" export * }' > "$stage/locale-module/module.modulemap"
echo "=== Compile package-local Darwin locale bridge ==="
xcrun clang -arch "$arch" -mmacosx-version-min=14.0 -Wall -Wextra -Werror \
  -I "$locale_c/include" -c "$locale_c/CmuxTerminalLocaleC.c" -o "$stage/locale.o"
echo "=== Compile actual Swift interop and pinned native engine ==="
xcrun swiftc -swift-version 6 -parse-as-library -target "$arch-apple-macos14.0" \
  -I "$stage/module" -I "$stage/locale-module" \
  "$stage/locale.o" \
  "$root/Packages/macOS/CmuxTerminalCore/Sources/CmuxTerminalCore/Interop/GhosttyRuntimeCInterop.swift" \
  "$root/scripts/native-host-probe/HostedInteropProbe.swift" \
  -Xlinker "$archive" \
  -framework AppKit -framework Metal -framework QuartzCore -framework IOSurface \
  -framework UniformTypeIdentifiers -framework Carbon -framework CoreText \
  -framework CoreGraphics -framework IOKit -framework Security -framework SystemConfiguration \
  -lc++ -lz -liconv -o "$app/Contents/MacOS/InteropProbe"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
python3 -u - "$app/Contents/MacOS/InteropProbe" "$stage" "$root/Resources" "$app/Contents/Resources" <<'PY'
import pathlib, subprocess, sys
stage, resources, bundled = map(pathlib.Path, sys.argv[2:5])
base = dict(HOME=str(stage/"home"), ZDOTDIR=str(stage/"home"),
            XDG_CONFIG_HOME=str(stage/"home"/"config"),
            XDG_DATA_HOME=str(stage/"home"/"data"),
            XDG_STATE_HOME=str(stage/"home"/"state"),
            XDG_CACHE_HOME=str(stage/"home"/"cache"),
            SHELL="/bin/sh", PATH="/usr/bin:/bin:/usr/sbin:/sbin",
            LANG="en_US.UTF-8", LC_NUMERIC="C", NO_COLOR="fixture-sentinel",
            GHOSTTY_RESOURCES_DIR=str(resources/"ghostty"),
            CMUX_NATIVE_INTEROP_ENGINE_RESOURCES=str(resources/"ghostty"),
            CMUX_NATIVE_INTEROP_RESOURCES=str(resources), GHOSTTY_LOG="stderr")
cases = [
    ("hosted", {}, ["+version"]),
    ("bundled-resources", {"CMUX_NATIVE_INTEROP_ENGINE_RESOURCES":str(bundled/"ghostty")}, ["+version"]),
    ("wrong-resource", {}, []),
    ("wrong-numeric", {"LC_NUMERIC":"de_DE.UTF-8"}, []),
    ("mismatched-time", {}, []),
    ("late", {}, []),
]
passed = 0
for mode, overrides, argv in cases:
    print("=== Swift interop case:", mode, "===")
    try:
        env = dict(base, CMUX_NATIVE_INTEROP_CASE=mode, **overrides)
        if mode == "bundled-resources":
            env.pop("GHOSTTY_RESOURCES_DIR")
        result = subprocess.run([sys.argv[1], *argv], cwd=stage/"work",
            env=env, timeout=45,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout, end="")
        passed += result.returncode == 0 and f"RESULT: PASS {mode}" in result.stdout.splitlines()
    except subprocess.TimeoutExpired:
        print("FAIL Swift interop case timed out")
print(f"SWIFT INTEROP MATRIX: {passed}/{len(cases)} cases passed")
sys.exit(0 if passed == len(cases) else 1)
PY
