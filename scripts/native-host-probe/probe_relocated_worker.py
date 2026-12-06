#!/usr/bin/env python3
"""Qualify relocation of the actual worker-only Mach-O and its existing helper.

Development-only: the nested directory is a fixture, not an installed native
module. Keep executable-relative frameworks/resources intact and never launch
the GUI, CLI, daemon, simulator device, or a personal pasteboard operation.
"""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid


def check(condition, message):
    if not condition:
        raise RuntimeError(message)
    print("PASS " + message, flush=True)


def run(*args, **kwargs):
    return subprocess.run(args, check=True, timeout=120, **kwargs)


def verify_code(path, deep=False):
    args = ["/usr/bin/codesign", "--verify", "--strict"]
    if deep:
        args.append("--deep")
    run(*args, str(path))


def verify_contained_links(bundle):
    root = bundle.resolve(strict=True)
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            path = Path(directory) / name
            if path.is_symlink():
                target = path.resolve(strict=True)
                if not target.is_relative_to(root):
                    raise RuntimeError("relocated helper has escaping symlink: " + str(path))


def package_fixture(source, helper):
    """Copy the existing worker closure; never edit the signed source app."""
    source_contents = source.parent.parent
    original_info = plistlib.loads((source_contents / "Info.plist").read_bytes())
    if original_info.get("CFBundleExecutable") != source.name:
        raise RuntimeError("source executable does not match staged app Info.plist")
    source_resources = source_contents / "Resources"
    source_plain = source_resources / "bin" / "cmux-paste-text-worker"
    verify_code(source)
    verify_code(source_plain)

    contents = helper / "Contents"
    # Preserve the original basename: Xcode Debug trampolines refer to the
    # matching sibling debug dylib by name.
    executable = contents / "MacOS" / source.name
    plain = contents / "Resources" / "bin" / "cmux-paste-text-worker"
    executable.parent.mkdir(parents=True, exist_ok=False)
    shutil.copy2(source, executable)
    # Debug builds may split the actual Swift code into a sibling dylib.
    # Preserve the exact signed companions, not arbitrary executables.
    for name in (source.name + ".debug.dylib", "__preview.dylib"):
        companion = source.parent / name
        if companion.exists():
            verify_code(companion)
            shutil.copy2(companion, executable.parent / name)
            verify_code(executable.parent / name)
            print("PASS preserved signed Debug companion: " + name, flush=True)
    # The current app target links executable-relative frameworks. Keep their
    # signed layout and relative symlinks rather than changing install names.
    shutil.copytree(source_contents / "Frameworks", contents / "Frameworks",
                    symlinks=True)
    # Conservatively retain resource bundles and other non-bin resources for
    # this probe. Only the original paste-text helper is needed from bin here.
    def ignore(directory, names):
        return {"bin"} if Path(directory) == source_resources and "bin" in names else set()

    shutil.copytree(source_resources, contents / "Resources",
                    symlinks=True, ignore=ignore)
    plain.parent.mkdir()
    shutil.copy2(source_plain, plain)
    info = {
        "CFBundleIdentifier": "com.cmuxterm.app.debug.native-worker-fixture." + uuid.uuid4().hex,
        "CFBundleName": "CMux Worker Fixture",
        "CFBundleExecutable": executable.name,
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": original_info["CFBundleVersion"],
        "CFBundleShortVersionString": original_info["CFBundleShortVersionString"],
        "LSUIElement": True,
    }
    if "LSMinimumSystemVersion" in original_info:
        info["LSMinimumSystemVersion"] = original_info["LSMinimumSystemVersion"]
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    verify_contained_links(helper)
    check(os.access(executable, os.X_OK) and os.access(plain, os.X_OK),
          "relocated worker and plain-text helper are executable")
    check(set(p.name for p in plain.parent.iterdir()) == {plain.name},
          "only the existing plain-text helper is included in Resources/bin")
    # Sign the new bundle, preserving the copied nested framework signatures.
    # --deep is verification only; no bypass or recursive ad-hoc re-sign.
    run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(helper))
    verify_code(helper, deep=True)
    verify_code(plain)
    check(True, "relocated helper bundle and plain-text helper signatures verified")
    return executable, plain


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: probe_relocated_worker.py <signed staged worker executable>")
    source = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="cmux-native-worker-relocation-") as tmp:
        # macOS /var and /private/var are aliases. Resolve both sides of
        # containment comparisons, including the temporary root itself.
        root = Path(tmp).resolve(strict=True)
        # No executable module or host app is created or registered by this probe.
        helper = root / "CmuxNative.bundle" / "Contents" / "Helpers" / "CmuxWorker.app"
        executable, plain = package_fixture(source, helper)
        check(executable.resolve().is_relative_to(root), "worker executable resolved inside disposable fixture")
        print("=== Relocated worker linked libraries ===", flush=True)
        run("/usr/bin/otool", "-L", str(executable))
        debug_library = executable.with_name(executable.name + ".debug.dylib")
        if debug_library.is_file():
            run("/usr/bin/otool", "-L", str(debug_library))
        print("=== Worker protocol checks from relocated helper ===", flush=True)
        subprocess.run([sys.executable, str(Path(__file__).with_name("test_worker_executable.py")),
                        str(executable)], check=True, timeout=240)
        # Unknown/no mode returns 64 before opening or inspecting any pasteboard.
        home = root / "home"
        home.mkdir()
        env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home),
               "TMPDIR": str(root), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
        result = subprocess.run([str(plain)], cwd=root, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
        check(result.returncode == 64 and not result.stdout,
              "relocated plain-text helper rejected missing mode without clipboard access")
        print("RESULT: PASS relocated worker helper fixture (not full hosted composition or production packaging)", flush=True)


if __name__ == "__main__":
    main()
