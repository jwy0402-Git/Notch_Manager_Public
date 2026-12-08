#!/usr/bin/env python3
"""릴리스 작업 폴더 — 버전·빌드 작업 중 잠깐 필요한 백업·후보를 한곳(`<저장소>/.release-work/`, git 제외)에 둔다.

데스크톱에 버전마다 폴더(시작 스냅샷·설치 전 DB 백업·후보·WIP)를 만들지 않는다. 게시가 끝나면 make_app.sh가
그 빌드(설치 전 DB 백업 preinstall_*는 남김)와 이전 빌드의 폴더를 지운다(prune). 실사용 데이터 원본·dist/·_backups/는 건드리지 않는다.

  release_workspace.py path <v0.1.3_B1> <종류> [--stamp]   폴더를 만들고 경로 출력 (종류: start·preinstall·wip·notes …)
  release_workspace.py keep-candidate <v0.1.3_B1> <staging 폴더> [--keep 2]
                                                            staging의 패키지·manifest·Windows 산출물만 candidate-N으로 복사
  release_workspace.py prune --published <v0.1.3_B1> [--dry-run]   게시한 빌드와 이전 빌드 폴더 삭제
  release_workspace.py list

위치는 환경 변수 NOTCH_RELEASE_WORK로 바꿀 수 있다(시험용).
"""
import argparse
import datetime
import os
from pathlib import Path
import re
import shutil
import sys

IDENTITY = re.compile(r"^v(\d+)\.(\d+)\.(\d+)_B([1-9]\d*)$")
KIND = re.compile(r"^[a-z0-9][a-z0-9_.-]*$")
CANDIDATE = re.compile(r"^candidate-(\d+)$")
# staging에서 후보로 남길 것: 게시·설치에 쓰는 패키지와 manifest(앱 번들·빌드 캐시는 zip에서 다시 풀 수 있어 복사하지 않는다)
# Windows는 일반 설치 파일만 — 개인용 사전 설정 설치 파일(windows/personal/, 1회용 등록 비밀 포함)은 복사하지 않는다.
# Android APK는 v0.1.3_B3부터 NotchBridge_Android_v<버전>_B<빌드>.apk, 그 전에는 NotchBridge_v<versionName>_B<versionCode>.apk.
CANDIDATE_FILES = ["NotchManager_v*.zip", "release.json", "android/NotchBridge_Android_v*.apk", "android/NotchBridge_v*.apk",
                   "android/apk-info.json", "windows/NotchBridge_Windows_v*.exe", "windows/windows-info.json"]


def default_root():
    env = os.environ.get("NOTCH_RELEASE_WORK")
    return Path(env) if env else Path(__file__).resolve().parents[2] / ".release-work"


def identity_key(name):
    m = IDENTITY.match(name)
    return tuple(int(x) for x in m.groups()) if m else None


def _identity_dir(root, identity):
    if identity_key(identity) is None:
        raise ValueError(f"버전·빌드 형식이 아닙니다: {identity!r} (예: v0.1.3_B1)")
    return Path(root) / identity


def work_path(root, identity, kind, stamp=False):
    if not KIND.match(kind):
        raise ValueError(f"종류 이름은 소문자·숫자·._-만: {kind!r}")
    name = f"{kind}_{datetime.datetime.now():%Y%m%d_%H%M%S}" if stamp else kind
    path = _identity_dir(root, identity) / name
    path.mkdir(parents=True, exist_ok=True)
    return path


def _safe_rmtree(root, target):
    """root 바로 아래(또는 그 아래) 실제 폴더만 지운다 — 심볼릭 링크·root 밖은 거부."""
    root = Path(root).resolve()
    if target.is_symlink() or not target.is_dir():
        return False
    if root not in target.resolve().parents:
        return False
    shutil.rmtree(target)
    return True


def keep_candidate(root, identity, staging, keep=2):
    staging = Path(staging)
    if not staging.is_dir():
        raise ValueError(f"staging 폴더가 없습니다: {staging}")
    files = [p for pattern in CANDIDATE_FILES for p in sorted(staging.glob(pattern)) if p.is_file()]
    if not files:
        raise ValueError(f"staging에 패키지가 없습니다: {staging}")
    base = _identity_dir(root, identity)
    base.mkdir(parents=True, exist_ok=True)
    numbers = [int(m.group(1)) for p in base.iterdir() if (m := CANDIDATE.match(p.name))]
    dest = base / f"candidate-{max(numbers, default=0) + 1}"
    for src in files:
        target = dest / src.relative_to(staging)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, target)
    candidates = sorted((p for p in base.iterdir() if CANDIDATE.match(p.name)), key=lambda p: int(CANDIDATE.match(p.name).group(1)))
    for old in candidates[:-keep] if keep > 0 else []:
        _safe_rmtree(root, old)
    return dest


def prune(root, published, dry_run=False):
    """만든 빌드와 그 이전 빌드의 작업 폴더를 지운다. 단, 방금 만든 빌드의 설치 전 DB 백업(preinstall_*)은 남긴다 —
    설치된 앱을 되돌릴 때 쓴다(2026-11-13: 게시 직후 정리로 이 백업까지 지워진 일이 있었다)."""
    limit = identity_key(published)
    if limit is None:
        raise ValueError(f"버전·빌드 형식이 아닙니다: {published!r}")
    root = Path(root)
    if not root.is_dir():
        return []
    folders = sorted((p for p in root.iterdir() if (k := identity_key(p.name)) is not None and k <= limit
                      and not p.is_symlink() and p.is_dir()), key=lambda p: identity_key(p.name))
    targets = []
    for folder in folders:
        if identity_key(folder.name) == limit:
            targets.extend(c for c in sorted(folder.iterdir()) if c.is_dir() and not c.is_symlink() and not c.name.startswith("preinstall_"))
        else:
            targets.append(folder)
    if dry_run:
        return targets
    removed = [p for p in targets if _safe_rmtree(root, p)]
    for folder in folders:
        if folder.exists() and not any(folder.iterdir()):
            folder.rmdir()
    return removed


def _size(path):
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file() and not f.is_symlink())


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("path")
    p.add_argument("identity")
    p.add_argument("kind")
    p.add_argument("--stamp", action="store_true")
    k = sub.add_parser("keep-candidate")
    k.add_argument("identity")
    k.add_argument("staging")
    k.add_argument("--keep", type=int, default=2)
    r = sub.add_parser("prune")
    r.add_argument("--published", required=True)
    r.add_argument("--dry-run", action="store_true")
    sub.add_parser("list")
    args = parser.parse_args(argv)
    root = default_root()
    try:
        if args.cmd == "path":
            print(work_path(root, args.identity, args.kind, stamp=args.stamp))
        elif args.cmd == "keep-candidate":
            print(keep_candidate(root, args.identity, args.staging, keep=args.keep))
        elif args.cmd == "prune":
            removed = prune(root, args.published, dry_run=args.dry_run)
            verb = "지울 대상" if args.dry_run else "정리함"
            for path in removed:
                print(f"[release-work] {verb}: {path.name}")
            if not removed:
                print("[release-work] 정리할 이전 빌드 작업 폴더 없음")
        else:
            if root.is_dir():
                for path in sorted(root.iterdir()):
                    print(f"{path.name}\t{_size(path) // (1 << 20)}MB")
    except ValueError as e:
        print(f"[release-work] {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
