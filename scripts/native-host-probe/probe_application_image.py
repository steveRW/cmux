#!/usr/bin/env python3
"""Load the already compiled full application Debug image in a disposable host.

No normal cmux startup, app delegate construction, personal profile access,
worker execution or production module registration is requested. This is a
load-only feasibility probe, not the final native-module build target.
"""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
from probe_relocated_worker import verify_code, verify_contained_links


def run(*args, **kwargs):
    return subprocess.run(args, check=True, timeout=120, **kwargs)


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: probe_application_image.py <qualified worker-only Debug app>")
    source = Path(sys.argv[1]).resolve(strict=True)
    info = plistlib.loads((source / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != "com.cmuxterm.app.debug.ep.native.worker.only":
        raise RuntimeError("refusing non-qualified worker-only build identity")
    if info.get("CFBundleExecutable") != "cmux DEV":
        raise RuntimeError("unexpected Debug executable")
    image = source / "Contents/MacOS/cmux DEV.debug.dylib"
    verify_code(image)

    with tempfile.TemporaryDirectory(prefix="cmux-native-image-") as tmp:
        root = Path(tmp).resolve(strict=True)
        app = root / "CMux Independent Host.app"
        contents = app / "Contents"
        host = contents / "MacOS/NativeImageHost"
        bundle = contents / "PlugIns/CmuxImageProbe.bundle"
        module = bundle / "Contents/MacOS" / image.name
        host.parent.mkdir(parents=True)
        module.parent.mkdir(parents=True)
        shutil.copy2(image, module)
        # Reuse the actual framework closure without modifying install names.
        # The host supplies the executable-relative Frameworks directory.
        shutil.copytree(source / "Contents/Frameworks", contents / "Frameworks", symlinks=True)
        resource_root = source / "Contents/Resources"

        def ignore(directory, names):
            return {"bin"} if Path(directory) == resource_root and "bin" in names else set()

        shutil.copytree(resource_root, bundle / "Contents/Resources", symlinks=True, ignore=ignore)
        identity = "com.cmuxterm.app.debug.native-image-fixture." + uuid.uuid4().hex
        for directory, metadata in (
            (contents, dict(CFBundleIdentifier=identity, CFBundleName="Independent Image Host",
                            CFBundleExecutable=host.name, CFBundlePackageType="APPL",
                            CFBundleVersion="1", LSUIElement=True)),
            (bundle / "Contents", dict(CFBundleIdentifier=identity + ".module",
                                      CFBundleName="CMux Image Probe",
                                      CFBundleExecutable=module.name, CFBundlePackageType="BNDL",
                                      CFBundleVersion="1")),
        ):
            (directory / "Info.plist").write_bytes(plistlib.dumps(metadata))
        run("xcrun", "clang", "-arch", os.uname().machine, "-mmacosx-version-min=14.0",
            "-fobjc-arc", "-framework", "AppKit", "-Wl,-rpath,@executable_path/../Frameworks",
            str(Path(__file__).with_name("ApplicationImageHost.m")), "-o", str(host))
        verify_contained_links(app)
        run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(bundle))
        run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(app))
        verify_code(app, deep=True)
        print("PASS signed independent host and original-image bundle verified", flush=True)
        run("/usr/bin/otool", "-L", str(module))

        home = root / "home"
        home.mkdir()
        work = root / "work"
        work.mkdir()
        env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "ZDOTDIR": str(home),
               "TMPDIR": str(root), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh"}
        for name in ("CONFIG", "DATA", "STATE", "CACHE"):
            env[f"XDG_{name}_HOME"] = str(home / name.lower())
        subprocess.run([str(host), str(bundle)], cwd=work, env=env, check=True, timeout=60)


if __name__ == "__main__":
    main()
