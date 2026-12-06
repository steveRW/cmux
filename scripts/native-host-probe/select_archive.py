#!/usr/bin/env python3
"""Resolve only the pinned macOS static archive for the isolated host probe."""
import plistlib
import sys
from pathlib import Path

PIN = "ef4f1570d62117ebc51e3b0f07ad4f34032267b6"
KEY = PIN + "-crashsubdir-cmux-crash-sentry-off-noi18n-v2"


def select_archive(framework, arch):
    root = Path(framework).resolve(strict=True)
    if (root / ".ghostty_sha").read_text().strip() != PIN:
        raise ValueError("GhosttyKit source stamp does not match the probe pin")
    if (root / ".ghostty_state_key").read_text().strip() != KEY:
        raise ValueError("GhosttyKit build flavor/state does not match the probe pin")
    with (root / "Info.plist").open("rb") as stream:
        manifest = plistlib.load(stream)
    matches = [
        entry for entry in manifest["AvailableLibraries"]
        if entry.get("SupportedPlatform") == "macos"
        and not entry.get("SupportedPlatformVariant")
        and arch in entry.get("SupportedArchitectures", [])
    ]
    if len(matches) != 1:
        raise ValueError(f"expected exactly one macOS library for {arch}, got {len(matches)}")
    entry = matches[0]
    identifier, library = entry["LibraryIdentifier"], entry["LibraryPath"]
    for part in (identifier, library):
        if not isinstance(part, str) or part in ("", ".", "..") or Path(part).name != part:
            raise ValueError("invalid library path component")
    if entry.get("BinaryPath", library) != library or not library.endswith(".a"):
        raise ValueError("expected a manifest-declared static archive")
    archive = (root / identifier / library).resolve(strict=True)
    if not archive.is_relative_to(root) or not archive.is_file():
        raise ValueError("archive is not a file inside the pinned XCFramework")
    return archive


if __name__ == "__main__":
    try:
        if len(sys.argv) != 3:
            raise ValueError("usage: select_archive.py XCFRAMEWORK ARCH")
        print(select_archive(sys.argv[1], sys.argv[2]))
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(f"FAIL GhosttyKit archive selection: {error}")
