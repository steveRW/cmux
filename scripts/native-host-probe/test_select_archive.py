#!/usr/bin/env python3
"""Portable manifest regression tests; no Ghostty or macOS dependency."""
import plistlib
import tempfile
import unittest
from pathlib import Path
from select_archive import KEY, PIN, select_archive


class ArchiveSelectionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "GhosttyKit.xcframework"
        self.root.mkdir()
        (self.root / ".ghostty_sha").write_text(PIN + "\n")
        (self.root / ".ghostty_state_key").write_text(KEY + "\n")
        self.mac = dict(LibraryIdentifier="macos-arm64_x86_64",
                        LibraryPath="ghostty-internal.a",
                        BinaryPath="ghostty-internal.a",
                        SupportedPlatform="macos",
                        SupportedArchitectures=["arm64", "x86_64"])
        self.ios = dict(self.mac, LibraryIdentifier="ios-arm64",
                        SupportedPlatform="ios")
        self.archive = self.root / self.mac["LibraryIdentifier"] / self.mac["LibraryPath"]
        self.archive.parent.mkdir()
        self.archive.touch()
        self.manifest([self.ios, self.mac])

    def manifest(self, entries):
        (self.root / "Info.plist").write_bytes(plistlib.dumps({"AvailableLibraries": entries}))

    def test_actual_installed_filename_and_architecture(self):
        for arch in ("arm64", "x86_64"):
            self.assertEqual(select_archive(self.root, arch), self.archive.resolve())

    def test_missing_archive(self):
        self.archive.unlink()
        with self.assertRaises(FileNotFoundError):
            select_archive(self.root, "arm64")

    def test_wrong_stamp(self):
        (self.root / ".ghostty_state_key").write_text("wrong")
        with self.assertRaises(ValueError):
            select_archive(self.root, "arm64")

    def test_wrong_platform_or_architecture(self):
        self.manifest([self.ios])
        with self.assertRaises(ValueError):
            select_archive(self.root, "arm64")
        self.manifest([self.mac])
        with self.assertRaises(ValueError):
            select_archive(self.root, "unsupported")

    def test_ambiguous_slice(self):
        self.manifest([self.mac, self.mac])
        with self.assertRaises(ValueError):
            select_archive(self.root, "arm64")

    def test_path_escape(self):
        self.manifest([dict(self.mac, LibraryIdentifier="../outside")])
        with self.assertRaises(ValueError):
            select_archive(self.root, "arm64")


if __name__ == "__main__":
    unittest.main()
