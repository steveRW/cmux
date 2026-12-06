#!/usr/bin/env bash
# Development-only isolated engine probe; does not build, launch or replace cmux.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
header="$root/ghostty/include"
if [[ "$(git -C "$root/ghostty" rev-parse HEAD)" != ef4f1570d62117ebc51e3b0f07ad4f34032267b6 ]]; then
  echo "FAIL Ghostty source pin mismatch" >&2
  exit 1
fi
if [[ ! -f "$header/ghostty.h" ]]; then
  echo "FAIL canonical Ghostty header missing" >&2
  exit 1
fi
arch="$(uname -m)"
archive="$(python3 "$root/scripts/native-host-probe/select_archive.py" "$root/GhosttyKit.xcframework" "$arch")"
printf 'Selected pinned macOS archive: %s\n' "$archive"
xcrun lipo "$archive" -verify_arch "$arch"
stage="$(mktemp -d "${TMPDIR:-/tmp}/cmux-native-engine.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Ghostty Native Host.app"
bundle="$app/Contents/PlugIns/GhosttyNativeProbe.bundle"
identity="com.cmuxterm.app.debug.native-host-probe.$(uuidgen | tr '[:upper:]' '[:lower:]')"
mkdir -p "$app/Contents/MacOS" "$bundle/Contents/MacOS" "$stage/home" "$stage/work"
python3 - "$app" "$bundle" "$identity" <<'PY'
import plistlib, sys
from pathlib import Path
app, bundle = map(Path, sys.argv[1:3])
identity = sys.argv[3]
for path, info in [
    (app, dict(CFBundleIdentifier=identity, CFBundleName="Ghostty Native Host",
               CFBundleExecutable="NativeHost", CFBundlePackageType="APPL",
               CFBundleVersion="1", CFBundleShortVersionString="1.0")),
    (bundle, dict(CFBundleIdentifier=identity+".engine", CFBundleName="GhosttyNativeProbe",
                  CFBundleExecutable="GhosttyNativeProbe", CFBundlePackageType="BNDL",
                  NSPrincipalClass="CMUXGhosttyNativeProbe"))
]:
    with (path / "Contents/Info.plist").open("wb") as f:
        plistlib.dump(info, f)
PY
# Use the same pinned static engine and framework linkage as the native app.
# Keep the host executable entirely independent of the engine.
echo "=== Compile engine bundle ==="
xcrun clang -arch "$arch" -mmacosx-version-min=14.0 -fobjc-arc -fblocks \
  -bundle -I "$header" "$root/scripts/native-host-probe/GhosttyProbe.m" "$archive" \
  -framework AppKit -framework Metal -framework QuartzCore -framework IOSurface \
  -framework UniformTypeIdentifiers -framework Carbon -framework CoreText \
  -framework CoreGraphics -framework IOKit -framework Security -framework SystemConfiguration \
  -lc++ -lz -liconv -o "$bundle/Contents/MacOS/GhosttyNativeProbe"
echo "=== Compile independent host ==="
xcrun clang -arch "$arch" -mmacosx-version-min=14.0 -fobjc-arc -fblocks \
  "$root/scripts/native-host-probe/Host.m" -framework AppKit \
  -o "$app/Contents/MacOS/NativeHost"
echo "=== Sign and verify fixture ==="
codesign --force --sign - "$bundle"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
cat > "$stage/fixture.sh" <<'SH'
#!/bin/sh
trap 'exit 1' HUP INT TERM
printf '%s\n' started > .probe-child-started
printf '%s\n' NATIVE_PROBE_READY
IFS= read -r input || exit 1
[ "$input" = native-probe-input ] || exit 2
printf '%s\n' verified > .probe-child-replied
printf '%s\n' NATIVE_PROBE_REPLY_OK
SH
# A fresh isolated child environment only; never change the user's shell
# profile, cmux config, socket, Keychain, or global environment.
echo "=== Run independent host fixture ==="
python3 -u - "$app/Contents/MacOS/NativeHost" "$stage" "$root/Resources/ghostty" <<'PY'
import os, pathlib, subprocess, sys
stage = pathlib.Path(sys.argv[2])
env = {k:v for k,v in os.environ.items() if not k.startswith(("CMUX_", "GHOSTTY_", "XDG_", "DYLD_", "ZDOTDIR", "BASH_ENV", "ENV", "TMUX"))}
env.update(HOME=str(stage/"home"), ZDOTDIR=str(stage/"home"),
           XDG_CONFIG_HOME=str(stage/"home"/"config"), XDG_DATA_HOME=str(stage/"home"/"data"),
           XDG_STATE_HOME=str(stage/"home"/"state"), XDG_CACHE_HOME=str(stage/"home"/"cache"),
           SHELL="/bin/sh", PATH="/usr/bin:/bin:/usr/sbin:/sbin",
           GHOSTTY_RESOURCES_DIR=sys.argv[3],
           TERMINFO=str(pathlib.Path(sys.argv[3])/"terminfo"),
           CMUX_NATIVE_PROBE_DIRECTORY=str(stage/"work"),
           GHOSTTY_LOG="stderr")
try:
    result = subprocess.run([sys.argv[1]], env=env, cwd=stage/"work", timeout=60)
except subprocess.TimeoutExpired:
    print("FAIL independent native host exceeded 60 seconds")
    sys.exit(1)
finally:
    for marker in (".probe-child-started", ".probe-child-replied"):
        print(f"Fixture {marker}: {'present' if (stage/'work'/marker).is_file() else 'absent'}")
sys.exit(result.returncode)
PY
