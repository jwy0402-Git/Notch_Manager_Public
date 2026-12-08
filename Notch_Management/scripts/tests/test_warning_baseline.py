#!/usr/bin/env python3
"""Warning baseline normalizer tests."""
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import warning_baseline as wb  # noqa: E402

ROOT = "/Users/me/Notch_Manager/Notch_Management"
LOG = f"""\
{ROOT}/Notch_Management/Managers/A.swift:10:5: warning: call to main actor-isolated initializer 'init()' [#ActorIsolatedCall]
    |                                   `- warning: call to main actor-isolated initializer 'init()' [#ActorIsolatedCall]
{ROOT}/Notch_Management/Managers/A.swift:10:5: warning: call to main actor-isolated initializer 'init()' [#ActorIsolatedCall]
{ROOT}/Notch_Management/Managers/A.swift:42:9: warning: call to main actor-isolated initializer 'init()' [#ActorIsolatedCall]
<unknown>:0: warning: main actor-isolated conformance of 'X' to 'Equatable'
2026-10-30 19:58:57.658 appintentsmetadataprocessor[65755:33603053] warning: Metadata extraction skipped
** BUILD SUCCEEDED **
"""


class NormalizeTests(unittest.TestCase):
    def test_counts_primary_diagnostics_only(self):
        counts = wb.normalize(LOG, ROOT)
        key = "Notch_Management/Managers/A.swift\tcall to main actor-isolated initializer 'init()' [#ActorIsolatedCall]"
        # 같은 줄 반복 출력·소스 발췌 echo·도구 로그는 세지 않고, 다른 줄의 같은 경고는 따로 센다
        self.assertEqual(counts[key], 2)
        self.assertEqual(counts["<unknown>\tmain actor-isolated conformance of 'X' to 'Equatable'"], 1)
        self.assertEqual(sum(counts.values()), 3)

    def test_line_shift_is_not_a_new_warning(self):
        shifted = LOG.replace(":10:5:", ":17:5:").replace(":42:9:", ":51:9:")
        new, resolved = wb.compare(wb.normalize(LOG, ROOT), wb.normalize(shifted, ROOT))
        self.assertEqual((new, resolved), ({}, {}))

    def test_private_tmp_alias_maps_to_same_path(self):
        log = "/tmp/wt/Notch_Management/X.swift:1:1: warning: w\n"
        self.assertEqual(wb.normalize(log, "/private/tmp/wt"), wb.normalize(log, "/tmp/wt"))
        self.assertIn("Notch_Management/X.swift\tw", wb.normalize(log, "/private/tmp/wt"))

    def test_new_and_resolved_warnings_are_detected(self):
        base = wb.normalize(LOG, ROOT)
        current = wb.normalize(LOG + f"{ROOT}/Notch_Management/B.swift:3:1: warning: new one\n", ROOT)
        current.pop("<unknown>\tmain actor-isolated conformance of 'X' to 'Equatable'")
        new, resolved = wb.compare(base, current)
        self.assertEqual(new, {"Notch_Management/B.swift\tnew one": 1})
        self.assertEqual(resolved, {"<unknown>\tmain actor-isolated conformance of 'X' to 'Equatable'": 1})

    def test_check_fails_only_on_new_warnings(self):
        with tempfile.TemporaryDirectory() as tmp:
            log, baseline = Path(tmp) / "build.log", Path(tmp) / "baseline.tsv"
            log.write_text(LOG)
            self.assertEqual(wb.main(["x", "update", str(log), str(baseline), ROOT]), 0)
            self.assertEqual(wb.main(["x", "check", str(log), str(baseline), ROOT]), 0)
            self.assertEqual(wb.load(baseline), wb.normalize(LOG, ROOT))
            log.write_text(LOG.replace("<unknown>:0: warning", "/x.swift:1:1: warning"))
            # 하나가 사라지고(해소) 하나가 생겼다(신규) — 개수는 같아도 실패해야 한다
            self.assertEqual(wb.main(["x", "check", str(log), str(baseline), ROOT]), 1)


if __name__ == "__main__":
    unittest.main()
