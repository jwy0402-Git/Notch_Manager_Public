#!/usr/bin/env python3
"""버전별 게시 — dist/<v버전_B빌드>/에 플랫폼별 폴더로 한 번에(원자적으로) 놓고, 이전 것은 dist/old/로 옮긴다.

  dist/
  ├── v0.1.3_B1/
  │   ├── NotchManager_macOS/NotchManager_v0.1.3_B1.zip
  │   ├── Android_NotchBridge/NotchBridge_v0.1.2_B3.apk        (다시 빌드하지 않았으면 이전 게시본 그대로 — 상태를 사실대로 기록)
  │   │     다시 빌드한 APK는 v0.1.3_B3부터 릴리스 식별자 이름 NotchBridge_Android_v<버전>_B<빌드>.apk(내부 versionCode는 별개),
  │   │     예전 이름 NotchBridge_v<versionName>_B<versionCode>.apk도 계속 인식한다(이전 게시본 찾기·old/ 이동·검증)
  │   ├── Windows_NotchBridge/NotchBridge_Windows_v0.1.3_B1.exe
  │   │   ├── NotchBridge_Personal_CodeSigning.cer             (자체 서명했을 때만)
  │   │   └── personal/                                        (이 Mac 전용 설치 파일 — 1회용 등록 비밀 포함, checksums·manifest 제외)
  │   ├── release_manifest.json
  │   ├── checksums.sha256
  │   └── qa/
  └── old/
      ├── v0.1.2_B4/          ← 이전 버전 폴더·루트에 남은 예전 게시 파일이 자동으로 옮겨진다
      └── v0.1.3_B1_<시각>/   ← 같은 버전·빌드를 다시 만들면 기존 폴더를 이렇게 보관(지우거나 덮어쓰지 않음)

순서: 임시 폴더(dist/.<id>.incoming)에 모아 checksums를 확인 → 같은 식별자의 기존 폴더를 old/로 → rename으로 확정
→ 다른 버전 폴더·예전 releases/ 게시본·루트의 예전 파일을 old/로. 확정이 실패하면 기존 폴더를 되돌리고 임시 폴더만 지운다.

  publish_versioned.py <dist> <identity> --package <zip> --manifest <release.json>
        [--apk <apk> --apk-status unchanged|rebuilt] [--windows <exe> <windows-info.json>] [--cer <cer>]
        [--personal <폴더>] [--qa <폴더>]
  publish_versioned.py --add-personal <dist> <identity> <폴더>   이미 만든 버전 폴더에 개인용 설치 파일만 넣는다(이전 personal은 old/로)
"""
import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys

IDENTITY = re.compile(r"^v(\d+)\.(\d+)\.(\d+)_B([1-9]\d*)$")
MAC_DIR, ANDROID_DIR, WINDOWS_DIR, PERSONAL_DIR = "NotchManager_macOS", "Android_NotchBridge", "Windows_NotchBridge", "personal"
LEGACY_ROOT = ("NotchManager_v*.zip", "NotchBridge_v*.apk", "NotchBridge_Android_v*.apk", "release.json", "reports")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def stamp():
    return datetime.now().strftime("%Y%m%d_%H%M%S")


def free_name(old, name):
    """old/ 안에서 겹치지 않는 이름(겹치면 _<시각>, 그래도 겹치면 번호)."""
    candidate = old / name
    if not candidate.exists():
        return candidate
    base = f"{name}_{stamp()}"
    candidate, n = old / base, 2
    while candidate.exists():
        candidate, n = old / f"{base}_{n}", n + 1
    return candidate


def archive(path, old, name=None):
    old.mkdir(parents=True, exist_ok=True)
    target = free_name(old, name or path.name)
    os.rename(path, target)
    return target


def _copy_into(dest_dir, src):
    dest_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dest_dir / Path(src).name)
    return dest_dir / Path(src).name


def build_incoming(incoming, identity, package, data, apk, apk_status, windows, cer, personal, qa):
    artifacts = [_copy_into(incoming / MAC_DIR, package)]
    publish = {"layout": "versioned/v2", "android": None, "windows": None, "personal": None}
    if apk:
        if apk_status not in ("unchanged", "rebuilt"):
            raise ValueError("apk status must be unchanged or rebuilt")
        if apk_name_key(Path(apk).name) is None:
            raise ValueError(f"unrecognized APK name: {Path(apk).name}")
        if apk_status == "rebuilt" and Path(apk).name != release_apk_name(identity):
            raise ValueError(f"a rebuilt APK must be named {release_apk_name(identity)} (got {Path(apk).name})")
        copied = _copy_into(incoming / ANDROID_DIR, apk)
        artifacts.append(copied)
        publish["android"] = {"package_name": copied.name, "sha256": sha256(copied),
                              "status": "unchanged (previously published build, copied as is)" if apk_status == "unchanged" else "rebuilt in this build"}
    if windows:
        exe, info_path = Path(windows[0]), Path(windows[1])
        info = json.loads(info_path.read_text())
        if info.get("package_name") != exe.name or info.get("sha256") != sha256(exe):
            raise ValueError("windows-info.json does not match the installer")
        if info.get("provisioned"):
            raise ValueError("the provisioned (personal) installer goes to Windows_NotchBridge/personal/, never as the release package")
        artifacts.append(_copy_into(incoming / WINDOWS_DIR, exe))
        publish["windows"] = {k: info.get(k) for k in ("package_name", "sha256", "signing_status", "signing_cert_sha256",
                                                       "trusted_by_default", "timestamped", "provisioning_schema_version")}
        publish["windows"]["runtime_verified_on_windows"] = False
        if cer:
            artifacts.append(_copy_into(incoming / WINDOWS_DIR, cer))
    if personal:
        publish["personal"] = place_personal(incoming / WINDOWS_DIR / PERSONAL_DIR, personal)
    record = {**data, "publish": publish}
    (incoming / "release_manifest.json").write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    lines = [f"{sha256(a)}  {a.relative_to(incoming).as_posix()}" for a in artifacts]
    lines.append(f"{sha256(incoming / 'release_manifest.json')}  release_manifest.json")
    (incoming / "checksums.sha256").write_text("\n".join(lines) + "\n")
    qa_dir = incoming / "qa"
    if qa and Path(qa).is_dir():
        shutil.copytree(qa, qa_dir)
    else:
        qa_dir.mkdir()
        (qa_dir / "README.md").write_text(f"# {identity} QA\n\n검증 기록은 저장소 qa/{identity}/·docs/notchbridge/에 있다.\n")


def place_personal(dest, source):
    """개인용 설치 파일 폴더를 그대로 복사한다(0700/0600). 비밀은 manifest·checksums에 넣지 않고 존재·등록 ID·만료만 기록."""
    source = Path(source)
    shutil.copytree(source, dest)
    os.chmod(dest, 0o700)
    for p in dest.iterdir():
        if p.suffix == ".exe":
            os.chmod(p, 0o600)
    info_path = dest / "personal-info.json"
    info = json.loads(info_path.read_text()) if info_path.exists() else {}
    return {"present": True, "enrollment_id": info.get("enrollment_id"), "expires_at": info.get("expires_at"), "target_alias": info.get("target_alias")}


def publish(dist, identity, package, manifest, apk=None, apk_status="unchanged", windows=None, cer=None, personal=None, qa=None):
    if not IDENTITY.match(identity):
        raise ValueError(f"identity format: {identity!r}")
    dist, package = Path(dist), Path(package)
    if package.name != f"NotchManager_{identity}.zip":
        raise ValueError("Mac package name does not match the identity")
    data = json.loads(Path(manifest).read_text())
    if data.get("release_identity") != identity or data.get("sha256") != sha256(package):
        raise ValueError("manifest does not match the Mac package")
    dist.mkdir(parents=True, exist_ok=True)
    old = dist / "old"
    incoming = dist / f".{identity}.incoming"
    if incoming.exists():
        shutil.rmtree(incoming)
    incoming.mkdir()
    moves = []
    replaced = None
    target = dist / identity
    try:
        build_incoming(incoming, identity, package, data, apk, apk_status, windows, cer, personal, qa)
        if verify(incoming)[1]:
            raise ValueError("checksum verification failed before publish")
        if target.exists():
            replaced = archive(target, old, f"{identity}_{stamp()}")
            moves.append((target, replaced))
        os.rename(incoming, target)
    except BaseException:
        shutil.rmtree(incoming, ignore_errors=True)
        if replaced is not None and not target.exists():
            os.rename(replaced, target)
        raise
    moves.extend(archive_previous(dist, identity))
    return target, moves


def archive_previous(dist, identity):
    """새 버전 폴더를 확정한 뒤: 다른 버전 폴더, 예전 releases/ 게시본, 루트에 남은 예전 게시 파일을 old/로 옮긴다."""
    old, moves = dist / "old", []
    for p in sorted(dist.iterdir()):
        if p.is_dir() and not p.is_symlink() and IDENTITY.match(p.name) and p.name != identity:
            moves.append((p, archive(p, old)))
    releases = dist / "releases"
    if releases.is_dir() and not releases.is_symlink():
        for p in sorted(releases.iterdir()):
            if p.is_dir() and IDENTITY.match(p.name):
                moves.append((p, archive(p, old, f"{p.name}_releases-layout")))
        leftovers = [p for p in releases.iterdir() if p.name != ".DS_Store"]
        if not leftovers:
            shutil.rmtree(releases)
    legacy = [p for pattern in LEGACY_ROOT for p in sorted(dist.glob(pattern)) if not p.is_symlink()]
    if legacy:
        legacy_id = None
        if (dist / "release.json").is_file():
            legacy_id = json.loads((dist / "release.json").read_text()).get("release_identity")
        if not legacy_id:
            zips = [p for p in legacy if p.suffix == ".zip"]
            legacy_id = zips[0].stem.replace("NotchManager_", "") if zips else "legacy-root"
        folder = free_name(old, legacy_id)
        folder.mkdir(parents=True)
        for p in legacy:
            target = folder / p.name
            os.rename(p, target)
            moves.append((p, target))
    return moves


def add_personal(dist, identity, personal):
    """이미 만든 버전 폴더에 개인용 설치 파일만 넣는다. 이전 personal/은 old/<id>_personal_<시각>/로 옮긴다."""
    target = Path(dist) / identity
    if not target.is_dir():
        raise FileNotFoundError(f"{target} — 먼저 ./make_app.sh로 이 버전·빌드를 만드세요")
    dest = target / WINDOWS_DIR / PERSONAL_DIR
    moved = None
    if dest.exists():
        moved = archive(dest, Path(dist) / "old", f"{identity}_personal_{stamp()}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    place_personal(dest, personal)
    return dest, moved


def verify(release_dir):
    """checksums.sha256의 모든 항목(하위 폴더 경로 포함)이 실제 파일과 같은지. (확인한 항목, 실패 항목)."""
    release_dir = Path(release_dir)
    checked, failed = [], []
    sums = release_dir / "checksums.sha256"
    if not sums.exists():
        return checked, ["checksums.sha256 missing"]
    for line in sums.read_text().splitlines():
        if not line.strip():
            continue
        digest, name = line.split("  ", 1)
        path = release_dir / name
        bad_path = name.startswith("/") or ".." in Path(name).parts or PERSONAL_DIR in Path(name).parts
        if bad_path or not path.is_file() or sha256(path) != digest:
            failed.append(name)
        else:
            checked.append(name)
    return checked, failed


def latest_identity_dir(dist):
    dirs = [p for p in Path(dist).iterdir() if p.is_dir() and IDENTITY.match(p.name)] if Path(dist).is_dir() else []
    return max(dirs, key=lambda p: tuple(int(x) for x in IDENTITY.match(p.name).groups()), default=None)


# APK 이름(2026-11-16 사용자 결정): v0.1.3_B3부터 릴리스 식별자 NotchBridge_Android_v<버전>_B<빌드>.apk(내부 versionCode는 별개).
# 그 전 게시본은 NotchBridge_v<versionName>_B<versionCode>.apk — B의 뜻이 달라 두 이름을 섞어 정렬할 때는 새 이름이 언제나 앞선다.
APK_NAME = re.compile(r"^NotchBridge_Android_v(\d+)\.(\d+)\.(\d+)_B([1-9]\d*)\.apk$")
LEGACY_APK_NAME = re.compile(r"^NotchBridge_v(\d+)\.(\d+)\.(\d+)_B([1-9]\d*)\.apk$")


def release_apk_name(identity):
    return f"NotchBridge_Android_{identity}.apk"


def apk_name_key(name):
    """인식하는 게시 APK 이름이면 정렬 키((새 이름 여부, 숫자들)), 아니면 None(개발용 NotchBridge_Android_dev_* 등)."""
    for is_new, pattern in ((1, APK_NAME), (0, LEGACY_APK_NAME)):
        m = pattern.match(name)
        if m:
            return (is_new, *(int(x) for x in m.groups()))
    return None


def find_previous_apk(dist):
    """다시 빌드하지 않을 때 넣을(다시 빌드하면 versionCode를 비교할) Android APK: 최신 버전 폴더의 Android_NotchBridge/
    → dist 루트의 예전 게시본. 새 이름·예전 이름 모두. 예전 releases/ 배치의 APK는 쓰지 않는다
    (2026-11-13 그 게시본은 같은 버전을 다시 빌드한 것이었다)."""
    dist = Path(dist)
    latest = latest_identity_dir(dist)
    candidates = []
    if latest and (latest / ANDROID_DIR).is_dir():
        candidates = [p for p in (latest / ANDROID_DIR).iterdir() if p.is_file() and apk_name_key(p.name)]
    if not candidates and dist.is_dir():
        candidates = [p for p in dist.iterdir() if p.is_file() and apk_name_key(p.name)]
    return max(candidates, key=lambda p: apk_name_key(p.name), default=None)


def main(argv):
    if argv and argv[0] == "--find-apk":
        found = find_previous_apk(argv[1]) if len(argv) == 2 else None
        if not found:
            return 3
        print(found)
        return 0
    if argv and argv[0] == "--latest":
        found = latest_identity_dir(argv[1]) if len(argv) == 2 else None
        if not found:
            return 3
        print(found)
        return 0
    if argv and argv[0] == "--add-personal":
        if len(argv) != 4:
            print(__doc__, file=sys.stderr)
            return 64
        try:
            dest, moved = add_personal(argv[1], argv[2], argv[3])
        except (FileNotFoundError, OSError, ValueError) as e:
            print(f"PUBLISH_FAILED: {e}", file=sys.stderr)
            return 1
        if moved:
            print(f"Archived previous personal installer: {moved}")
        print(f"Personal installer: {dest}")
        return 0
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("dist")
    p.add_argument("identity")
    p.add_argument("--package", required=True)
    p.add_argument("--manifest", required=True)
    p.add_argument("--apk")
    p.add_argument("--apk-status", default="unchanged", choices=["unchanged", "rebuilt"])
    p.add_argument("--windows", nargs=2, metavar=("EXE", "INFO"))
    p.add_argument("--cer")
    p.add_argument("--personal")
    p.add_argument("--qa")
    a = p.parse_args(argv)
    try:
        target, moves = publish(a.dist, a.identity, a.package, a.manifest, a.apk, a.apk_status, a.windows, a.cer, a.personal, a.qa)
    except (ValueError, OSError) as e:
        print(f"PUBLISH_FAILED: {e}", file=sys.stderr)
        return 1
    for src, dst in moves:
        print(f"Archived: {Path(src).name} → old/{Path(dst).relative_to(Path(a.dist) / 'old')}")
    print(f"Published: {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
