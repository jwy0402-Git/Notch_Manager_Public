#!/usr/bin/env python3
"""QA bundle guard tests — 실제 Bundle ID·ad-hoc 서명·덮어쓰기를 서명 단계 전에 거부한다."""
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "make-qa-app.sh"


def make_source(tmp: Path) -> Path:
    app = tmp / "Source.app"
    (app / "Contents").mkdir(parents=True)
    with open(app / "Contents" / "Info.plist", "wb") as fh:
        plistlib.dump({"CFBundleIdentifier": "NTS.Notch-Management"}, fh)
    return app


def run(*args: str, **env: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["zsh", str(SCRIPT), *args],
        capture_output=True, text=True, env={**os.environ, **env},
    )


class MakeQAAppGuardTests(unittest.TestCase):
    def test_rejects_release_bundle_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "QA.app"
            result = run(str(make_source(Path(tmp))), str(out), QA_BUNDLE_ID="NTS.Notch-Management")
            self.assertEqual(result.returncode, 65)
            self.assertFalse(out.exists())

    def test_rejects_adhoc_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "QA.app"
            result = run(str(make_source(Path(tmp))), str(out), SIGNING_IDENTITY="-")
            self.assertEqual(result.returncode, 78)
            self.assertFalse(out.exists())

    def test_never_overwrites_existing_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "QA.app"
            out.mkdir()
            (out / "marker").write_text("keep")
            result = run(str(make_source(Path(tmp))), str(out))
            self.assertEqual(result.returncode, 73)
            self.assertEqual((out / "marker").read_text(), "keep")

    def test_rejects_missing_source_and_bad_arguments(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(run(str(Path(tmp) / "none.app"), str(Path(tmp) / "QA.app")).returncode, 66)
            self.assertEqual(run("only-one").returncode, 64)
            self.assertEqual(run(str(make_source(Path(tmp))), str(Path(tmp) / "QA.app"), "--dark").returncode, 64)


if __name__ == "__main__":
    unittest.main()
