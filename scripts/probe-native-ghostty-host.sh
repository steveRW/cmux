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
if [[ "$#" -gt 1 || ( "$#" -eq 1 && "$1" != "--policy-matrix" ) ]]; then
  echo "Usage: $0 [--policy-matrix]" >&2
  exit 64
fi
if [[ "$#" -eq 1 ]]; then
  xcrun clang -arch "$arch" -mmacosx-version-min=14.0 -Wall -Wextra \
    "$root/scripts/native-host-probe/PolicyChild.c" -o "$stage/PolicyChild"
  codesign --force --sign - "$stage/PolicyChild"
  codesign --verify --strict "$stage/PolicyChild"
fi
# A fresh isolated child environment only; never change the user's shell
# profile, cmux config, socket, Keychain, or global environment.
echo "=== Run independent host fixture ==="
python3 -u - "$app/Contents/MacOS/NativeHost" "$stage" "$root/Resources/ghostty" "${1:-}" <<'PY'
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
def run_case(name, child_env, work, low_limit=False):
    work.mkdir(exist_ok=True)
    child_env["CMUX_NATIVE_PROBE_DIRECTORY"] = str(work)
    print(f"=== Fixture case: {name} ===")
    command = [sys.argv[1]]
    if low_limit:
        command = [sys.executable, "-c",
                   "import os, resource, sys; _, hard = resource.getrlimit(resource.RLIMIT_NOFILE); "
                   "resource.setrlimit(resource.RLIMIT_NOFILE, (min(256, hard) if hard != resource.RLIM_INFINITY else 256, hard)); "
                   "os.execv(sys.argv[1], sys.argv[1:])", sys.argv[1]]
    try:
        result = subprocess.run(command, env=child_env, cwd=work, timeout=60)
        success = result.returncode == 0
    except subprocess.TimeoutExpired:
        print("FAIL independent native host exceeded 60 seconds")
        success = False
    for marker in (".probe-child-started", ".probe-child-replied"):
        present = (work/marker).is_file()
        print(f"Fixture {marker}: {'present' if present else 'absent'}")
        success = success and present
    print(f"{'PASS' if success else 'FAIL'} fixture case {name}")
    return success

if sys.argv[4] != "--policy-matrix":
    sys.exit(0 if run_case("original", env, stage/"work") else 1)

base = {k:v for k,v in env.items() if k not in ("LANG", "LANGUAGE", "LC_ALL") and not k.startswith("LC_")}
base.update(CMUX_NATIVE_PROBE_POLICY_MATRIX="1",
            CMUX_NATIVE_PROBE_POLICY_CHILD=str(stage/"PolicyChild"),
            CMUX_NATIVE_PROBE_EXPECTED_RESOURCES=sys.argv[3],
            NO_COLOR="fixture-sentinel")
cases = [
    ("finder-like-no-locale", {}, False),
    ("terminal-utf8-low-fd", {"LANG": "en_US.UTF-8"}, True),
    ("candidate-aligned", {"LANG": "en_US.UTF-8", "LC_NUMERIC": "C", "CMUX_NATIVE_PROBE_ALIGNED": "1"}, False),
]
results = [run_case(name, dict(base, **overrides), stage/("work-"+name), low)
           for name, overrides, low in cases]
print(f"POLICY MATRIX: {sum(results)}/{len(results)} cases passed")
sys.exit(0 if all(results) else 1)
PY
