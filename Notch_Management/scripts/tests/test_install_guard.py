#!/usr/bin/env python3
"""설치 경로 단일 작성자 잠금 · 설치 기록 · 빌드/설치 분리 (v0.1.2_B3 수리 2차).

Run: python3 -m unittest discover -s Notch_Management/scripts/tests -v
모든 테스트는 임시 폴더의 가짜 설치 대상만 쓴다 — 실제 `Notch Manager.app`·_backups는 건드리지 않는다.
"""
from pathlib import Path
import os
import subprocess
import tempfile
import time
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
GUARD = SCRIPTS / "install-guard.zsh"
ROOT_MAKE = SCRIPTS.parents[1] / "make_app.sh"
REAL_APP = SCRIPTS.parents[0] / "Notch Manager.app"


def zsh(script, env=None, timeout=20):
    full = dict(os.environ, **(env or {}))
    return subprocess.run(["zsh", "-c", f"source '{GUARD}'; {script}"], capture_output=True, text=True, env=full, timeout=timeout)


class InstallLockTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="install-guard-"))
        self.target = self.tmp / "Notch Manager.app"
        self.lock = self.tmp / ".Notch Manager.app.install-lock"
        self.log = self.tmp / "install-log.tsv"

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)])

    def test_second_writer_is_refused_while_first_holds_the_lock(self):
        holder = subprocess.Popen(["zsh", "-c", f"source '{GUARD}'; notch_lock_acquire '{self.target}' || exit 9; sleep 3; notch_lock_release"])
        try:
            for _ in range(50):
                if (self.lock / "owner").exists():
                    break
                time.sleep(0.05)
            second = zsh(f"notch_lock_acquire '{self.target}'", env={"NOTCH_INSTALL_LOG": str(self.log)})
            self.assertEqual(second.returncode, 75, second.stderr)
            self.assertIn("INSTALL_LOCKED", second.stderr)
            self.assertIn(f"pid={holder.pid}", second.stderr)
        finally:
            holder.wait(timeout=10)
        self.assertEqual(holder.returncode, 0)
        self.assertFalse(self.lock.exists(), "holder must release its own lock")

    def test_stale_lock_from_finished_process_is_cleared_and_logged(self):
        self.lock.mkdir()
        dead = subprocess.Popen(["true"]); dead.wait()
        (self.lock / "owner").write_text(f"pid={dead.pid} started=old actor=test script=test\n")
        result = zsh(f"notch_lock_acquire '{self.target}' && print acquired && notch_lock_release", env={"NOTCH_INSTALL_LOG": str(self.log)})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("acquired", result.stdout)
        self.assertIn("lock-stale-cleared", self.log.read_text())
        self.assertFalse(self.lock.exists())

    def test_fresh_lock_without_owner_is_treated_as_held(self):
        self.lock.mkdir()   # mkdir 직후 owner 기록 전 상태
        result = zsh(f"notch_lock_acquire '{self.target}'", env={"NOTCH_INSTALL_LOG": str(self.log)})
        self.assertEqual(result.returncode, 75)
        self.assertTrue(self.lock.exists(), "a just-created lock must not be broken")

    def test_release_only_removes_own_lock(self):
        self.lock.mkdir()
        (self.lock / "owner").write_text(f"pid={os.getpid()} started=x actor=other script=x\n")
        result = zsh(f"NOTCH_LOCK_HELD='{self.lock}'; notch_lock_release")
        self.assertEqual(result.returncode, 0)
        self.assertTrue(self.lock.exists(), "another process's lock must survive release()")

    def test_child_inherits_parent_lock_only_with_matching_parent_pid(self):
        script = (f"notch_lock_acquire '{self.target}' || exit 9; export NOTCH_LOCK_INHERITED=\"$(notch_lock_path '{self.target}')\"; "
                  f"zsh -c \"source '{GUARD}'; notch_lock_acquire '{self.target}' && print child-ok\"; notch_lock_release")
        result = zsh(script)
        self.assertIn("child-ok", result.stdout, result.stderr)
        self.assertFalse(self.lock.exists())
        # 상속 변수만 흉내 내고 부모가 아닌 경우 — 거부
        other = subprocess.Popen(["sleep", "5"])   # 살아 있지만 부모가 아닌 소유자
        self.addCleanup(other.kill)
        self.lock.mkdir()
        (self.lock / "owner").write_text(f"pid={other.pid} started=x actor=other script=x\n")
        forged = zsh(f"NOTCH_LOCK_INHERITED='{self.lock}' notch_lock_acquire '{self.target}'", env={"NOTCH_INSTALL_LOG": str(self.log)})
        self.assertEqual(forged.returncode, 75)

    def test_install_log_head_comes_from_repository_even_for_temp_targets(self):
        result = zsh(f"notch_install_log install '{self.target}' a b ''", env={"NOTCH_INSTALL_LOG": str(self.log)})
        self.assertEqual(result.returncode, 0, result.stderr)
        head = self.log.read_text().splitlines()[1].split("\t")[6]
        expected = subprocess.run(["git", "-C", str(SCRIPTS), "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
        self.assertEqual(head, expected)
        self.assertNotEqual(head, "?")

    def test_install_log_records_hashes_backup_and_actor(self):
        result = zsh(f"notch_install_log install '{self.target}' aaa bbb '{self.tmp}/bk.app'", env={"NOTCH_INSTALL_LOG": str(self.log), "AI_AGENT": "unit"})
        self.assertEqual(result.returncode, 0, result.stderr)
        header, row = self.log.read_text().splitlines()[:2]
        self.assertTrue(header.startswith("time\tevent\ttarget\tprev_cdhash\tnew_cdhash\tbackup\thead\tactor"))
        cols = row.split("\t")
        self.assertEqual(cols[1:6], ["install", str(self.target), "aaa", "bbb", f"{self.tmp}/bk.app"])
        self.assertTrue(cols[7].startswith("unit|"))


class BackupPruneTests(unittest.TestCase):
    """_backups의 이전 앱 백업은 최근 N개(기본 3)만 남긴다 — 이름 형식이 맞는 실제 폴더만, 설치 기록에 남긴다."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="install-guard-prune-"))
        self.target = self.tmp / "Notch Manager.app"
        self.backups = self.tmp / "_backups"
        self.backups.mkdir()
        self.log = self.backups / "install-log.tsv"
        self.stamps = ["20261101-065941", "20261102-112029", "20261103-171449", "20261104-113544", "20261106-111356"]
        for stamp in self.stamps:
            (self.backups / f"Notch Manager.{stamp}.app" / "Contents").mkdir(parents=True)
        (self.backups / "Other.20261101-000000.app").mkdir()                  # 다른 앱 이름
        (self.backups / "Notch Manager.manual.app").mkdir()                   # 형식이 다른 이름
        outside = self.tmp / "outside"; outside.mkdir(); (outside / "keep").write_text("x")
        os.symlink(outside, self.backups / "Notch Manager.20261001-000000.app")  # 가장 오래된 이름이지만 링크

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)])

    def prune(self, keep=None):
        env = {"NOTCH_INSTALL_LOG": str(self.log)}
        if keep is not None:
            env["NOTCH_APP_BACKUP_KEEP"] = keep
        return zsh(f"notch_prune_backups '{self.backups}' 'Notch Manager' '{self.target}'", env=env)

    def names(self):
        return sorted(p.name for p in self.backups.iterdir())

    def test_keeps_latest_three_and_logs_removed(self):
        result = self.prune()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.names(), sorted([f"Notch Manager.{s}.app" for s in self.stamps[-3:]]
                                              + ["Other.20261101-000000.app", "Notch Manager.manual.app",
                                                 "Notch Manager.20261001-000000.app", "install-log.tsv"]))
        self.assertTrue((self.tmp / "outside" / "keep").exists(), "symlink target untouched")
        rows = [r.split("\t") for r in self.log.read_text().splitlines()[1:]]
        self.assertEqual([r[1] for r in rows], ["backup-pruned", "backup-pruned"])
        self.assertEqual([Path(r[5]).name for r in rows], [f"Notch Manager.{s}.app" for s in self.stamps[:2]])

    def test_keep_override_and_invalid_values_never_delete_all(self):
        self.assertEqual(self.prune(keep="4").returncode, 0)
        self.assertNotIn(f"Notch Manager.{self.stamps[0]}.app", self.names())
        self.assertIn(f"Notch Manager.{self.stamps[1]}.app", self.names())
        for bad in ("0", "-1", "abc", ""):
            self.assertEqual(self.prune(keep=bad).returncode, 0)
        self.assertEqual(sum(n.startswith("Notch Manager.2026110") for n in self.names()), 3, "invalid keep falls back to 3")

    def test_missing_dir_is_a_no_op(self):
        result = zsh(f"notch_prune_backups '{self.tmp}/absent' 'Notch Manager' '{self.target}'", env={"NOTCH_INSTALL_LOG": str(self.log)})
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_build_script_prunes_only_after_successful_replace(self):
        script = (SCRIPTS / "build-standalone.sh").read_text()
        hook = 'notch_prune_backups "$BACKUP_DIR" "${OUTPUT:t:r}" "$OUTPUT"'
        self.assertIn(hook, script)
        self.assertLess(script.index('print "Previous app preserved: $BACKUP"'), script.index(hook))
        self.assertLess(script.index("install-failed"), script.index(hook), "never prune on the failure path")


class RootMakeAppTests(unittest.TestCase):
    """루트 make_app.sh — 기본은 빌드만, 설치·실행은 명시적 플래그. NOTCH_MAKE_DRY_RUN은 계획만 출력한다."""

    def run_make(self, *args, target):
        env = dict(os.environ, NOTCH_MAKE_DRY_RUN="1", NOTCH_INSTALL_TARGET=str(target))
        return subprocess.run(["zsh", str(ROOT_MAKE), *args], capture_output=True, text=True, env=env, timeout=30)

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="root-make-"))
        self.target = self.tmp / "Notch Manager.app"

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)])

    def test_default_is_build_only_and_never_touches_install_target(self):
        before = set(Path("/tmp").glob("notch-stage.*"))
        result = self.run_make(target=self.target)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("build-only", result.stdout)
        self.assertNotIn("install →", result.stdout)
        self.assertFalse(self.target.exists())
        # 결과는 매번 같은 위치(Notch_Management/build/staged), 시험 실행은 임시 폴더를 만들지 않는다
        self.assertIn(str(SCRIPTS.parents[0] / "build" / "staged" / "Notch Manager.app"), result.stdout)
        self.assertEqual(set(Path("/tmp").glob("notch-stage.*")), before)

    def test_install_and_launch_require_explicit_flags(self):
        self.assertIn("launch=false", self.run_make("--install", target=self.target).stdout)
        self.assertIn("launch=true", self.run_make("--install", "--launch", target=self.target).stdout)
        self.assertIn("launch=true", self.run_make("--run", target=self.target).stdout)
        refused = self.run_make("--launch", target=self.target)
        self.assertEqual(refused.returncode, 64)

    def test_finder_launcher_runs_build_install_launch(self):
        """Finder 더블클릭용 make_app.command — .sh는 기본 앱(Xcode·iTerm 등)에 따라 코드가 열릴 수 있어 .command로 실행한다."""
        launcher = ROOT_MAKE.with_name("make_app.command")
        self.assertTrue(launcher.exists())
        self.assertTrue(os.access(launcher, os.X_OK))
        env = dict(os.environ, NOTCH_MAKE_DRY_RUN="1", NOTCH_INSTALL_TARGET=str(self.target))
        result = subprocess.run(["zsh", str(launcher)], capture_output=True, text=True, env=env, timeout=30, stdin=subprocess.DEVNULL)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("launch=true", result.stdout)
        self.assertFalse(self.target.exists())

    def test_failed_build_relaunches_previously_running_app(self):
        text = ROOT_MAKE.read_text()
        self.assertIn("WAS_RUNNING=true", text)
        self.assertLess(text.index("WAS_RUNNING=true"), text.index("stopping running Notch Manager"))
        self.assertIn('if ! OUTPUT_APP="$APP_PATH" ./scripts/build-standalone.sh; then', text)

    def test_unknown_flag_prints_usage(self):
        self.assertEqual(self.run_make("--publish", target=self.target).returncode, 64)

    def test_build_script_takes_the_install_lock(self):
        text = (SCRIPTS / "build-standalone.sh").read_text()
        self.assertIn('notch_lock_acquire "$OUTPUT"', text)
        self.assertIn("notch_install_log install", text)
        self.assertLess(text.index('notch_lock_acquire "$OUTPUT"'), text.index("xcodebuild"))

    def test_real_app_is_not_used_by_these_tests(self):
        self.assertNotEqual(self.target.resolve(), REAL_APP.resolve())


class ReleasePreflightTests(unittest.TestCase):
    """게시 파이프라인(Notch_Management/make_app.sh) — 2026-11-13 사용자 결정: 같은 버전·빌드를 다시 만들면 거부하지 않고
    기존 폴더를 dist/old/<id>_<시각>/으로 옮긴 뒤 새로 만든다(publish_versioned.py, 시험은 test_publish_versioned)."""

    RELEASE_MAKE = SCRIPTS.parents[0] / "make_app.sh"

    def test_same_identity_is_archived_not_refused(self):
        text = self.RELEASE_MAKE.read_text()
        self.assertNotIn("PUBLISH_BLOCKED", text)
        self.assertIn("dist/old/<id>_<시각>/", text, "the archive rule is stated in the script header")
        self.assertIn('python3 "$ROOT/scripts/publish_versioned.py" "${PUBLISH_ARGS[@]}" || publish_failed', text)

    def test_publish_failure_has_clear_message_and_toolchain_check_precedes_build(self):
        text = self.RELEASE_MAKE.read_text()
        self.assertIn("PUBLISH_FAILED", text)
        self.assertLess(text.index("WINDOWS_PREFLIGHT"), text.index('build-android.sh'))
        self.assertLess(text.index("WINDOWS_PREFLIGHT"), text.index('build-standalone.sh" "${PASS[@]}"'))


if __name__ == "__main__":
    unittest.main()
