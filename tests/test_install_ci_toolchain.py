"""Offline checks for the integrity gate used during CI installation."""

import hashlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import install_ci_toolchain as ci


class ToolchainTest(unittest.TestCase):
    def test_member_paths_are_validated_before_unpacking(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sdk.zip"
            with ci.zipfile.ZipFile(path, "w") as archive:
                archive.writestr("bin/example", b"fixture")
                archive.writestr("../outside", b"fixture")
            with self.assertRaisesRegex(ValueError, "Unsafe"):
                ci.unpack(path, Path(tmp) / "home")
            self.assertFalse((Path(tmp) / "home/bin/example").exists())

    def test_reviewed_version_and_platforms(self):
        self.assertEqual(ci.VERSION, (Path(ci.__file__).parents[1] / ".moonbit-version").read_text().strip())
        with patch.object(ci, "download") as download:
            for system, version in [("linux", "latest"), ("unknown", ci.VERSION)]:
                with self.assertRaises(ValueError):
                    ci.install(None, system, version)
            download.assert_not_called()
        self.assertEqual(set(ci.PINS), {"linux", "windows"})
        for hashes in ci.PINS.values():
            for digest in hashes:
                self.assertRegex(digest, r"^[a-f0-9]{64}$")

    def test_mismatched_sdk_or_core_blocks_both_extractions(self):
        def fetch(args, check):
            self.assertTrue(check)
            self.assertEqual(args[args.index("--proto") + 1], "=https")
            self.assertEqual(args[args.index("--proto-redir") + 1], "=https")
            self.assertTrue(args[-1].startswith("https://cli.moonbitlang.com/"))
            self.assertIn(ci.VERSION.replace("+", "%2B"), args[-1])
            Path(args[args.index("--output") + 1]).write_bytes(b"fixture")

        ok = hashlib.sha256(b"fixture").hexdigest()
        for system in ci.PINS:
            for pins, expected in [((ok, "0" * 64), 2), (("0" * 64, ok), 1)]:
                with tempfile.TemporaryDirectory() as home, patch.dict(ci.PINS, {system: pins}), \
                        patch.object(ci.subprocess, "run", side_effect=fetch) as calls, \
                        patch.object(ci, "unpack") as unpack:
                    with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                        ci.install(Path(home), system, ci.VERSION)
                    self.assertEqual(calls.call_count, expected)
                    unpack.assert_not_called()


if __name__ == "__main__":
    unittest.main()
