#!/usr/bin/env python3
"""Publish a validated package while preserving the previous release.

Layout:
  dist/NotchManager_v<version>_B<build>.zip   latest package
  dist/NotchBridge_v<name>_B<code>.apk        latest Android Companion (when the manifest has "android")
  dist/release.json                           latest manifest
  dist/old/<package>.zip                      archived packages (original names)
  dist/old/<package>.release.json             manifest of each archived package
  dist/old/<companion>.apk                    archived Android Companion packages

Release ordering key is (version, build). CFBundleVersion carries the display
build and restarts per version, so it is never compared on its own.

Usage:
  publish_release.py <package.zip> <release.json> <dist> [<companion.apk>]
  publish_release.py --recover <dist>
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys

JOURNAL = ".publish-journal.json"
MANIFEST = "release.json"


def digest(path):
    value = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


APK_PATTERN = r"NotchBridge_v\d+\.\d+\.\d+_B[1-9]\d*\.apk"


def validate_android(apk, metadata, previous):
    """APK는 manifest의 android 항목과 짝이어야 하고, versionCode는 이전 게시보다 커야 한다(업데이트 설치 조건)."""
    android = metadata.get("android")
    if android is None and apk is None:
        return
    if android is None or apk is None:
        raise ValueError("APK and manifest android section must be given together")
    if not re.fullmatch(APK_PATTERN, apk.name) or apk.name != android["package_name"]:
        raise ValueError("APK name mismatch")
    if digest(apk) != android["sha256"]:
        raise ValueError("APK SHA-256 mismatch")
    before = (previous or {}).get("android")
    if before:
        if int(android["version_code"]) <= int(before["version_code"]):
            raise ValueError("Android versionCode must increase")
        if android["signing_cert_sha256"] != before["signing_cert_sha256"]:
            raise ValueError("Android signing certificate changed")


def validate_manifest(staged, metadata):
    identity = f"v{metadata['version']}_B{metadata['build']}"
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(metadata["version"])):
        raise ValueError(f"invalid version: {metadata['version']}")
    if not isinstance(metadata["build"], int) or metadata["build"] < 1:
        raise ValueError(f"invalid build: {metadata['build']}")
    if metadata["release_identity"] != identity:
        raise ValueError("release identity does not match version/build")
    if staged.name != metadata["package_name"] or staged.name != f"NotchManager_{identity}.zip":
        raise ValueError("package name mismatch")
    if digest(staged) != metadata["sha256"]:
        raise ValueError("package SHA-256 mismatch")


def archived_manifest(old, package_name):
    return old / (Path(package_name).stem + ".release.json")


def write_journal(dist, state):
    path = dist / JOURNAL
    temp = dist / (JOURNAL + ".tmp")
    temp.write_text(json.dumps(state, indent=2) + "\n")
    os.replace(temp, path)


def rollback(dist, state):
    """Return dist/ to the state recorded before the publication started."""
    old = dist / "old"
    current = dist / state["package_name"]
    apk_name = state.get("apk_name")
    leftovers = [dist / (state["package_name"] + ".incoming"), dist / (MANIFEST + ".incoming")]
    if apk_name:
        leftovers.append(dist / (apk_name + ".incoming"))
    for leftover in leftovers:
        if leftover.exists():
            leftover.unlink()
    if current.exists() and state["package_name"] not in state["previous_packages"]:
        current.unlink()
    if apk_name and (dist / apk_name).exists() and apk_name not in state.get("previous_apks", []):
        (dist / apk_name).unlink()
    backup = dist / (MANIFEST + ".backup")
    if backup.exists():
        if (dist / MANIFEST).exists():
            (dist / MANIFEST).unlink()
        os.rename(backup, dist / MANIFEST)
    elif not state["had_manifest"] and (dist / MANIFEST).exists():
        (dist / MANIFEST).unlink()
    for name in reversed(state["moved"]):
        if (old / name).exists() and not (dist / name).exists():
            os.rename(old / name, dist / name)
    for name in state["archived_manifests"]:
        if (old / name).exists():
            (old / name).unlink()
    (dist / JOURNAL).unlink(missing_ok=True)


def recover(dist):
    dist = Path(dist)
    path = dist / JOURNAL
    if not path.exists():
        print("no interrupted publication")
        return False
    state = json.loads(path.read_text())
    rollback(dist, state)
    print(f"rolled back interrupted publication of {state['package_name']}")
    return True


def publish(staged, manifest, dist, apk=None):
    staged, dist = Path(staged), Path(dist)
    apk = Path(apk) if apk else None
    metadata = json.loads(Path(manifest).read_text())
    validate_manifest(staged, metadata)
    previous_for_android = json.loads((dist / MANIFEST).read_text()) if (dist / MANIFEST).exists() else None
    validate_android(apk, metadata, previous_for_android)
    dist.mkdir(parents=True, exist_ok=True)
    if (dist / JOURNAL).exists():
        raise FileExistsError("interrupted publication found; run publish_release.py --recover")
    old = dist / "old"
    current = dist / staged.name
    if current.exists() or (old / staged.name).exists():
        same = current.exists() and digest(current) == metadata["sha256"]
        detail = "identical package" if same else "different content under the same identity"
        raise FileExistsError(f"release identity already published ({detail})")
    existing = sorted(p for p in dist.glob("NotchManager_v*.zip") if p.is_file())
    for package in existing:
        if (old / package.name).exists() or archived_manifest(old, package.name).exists():
            raise FileExistsError(f"archive collision: {package.name}")
    # Android Companion은 새 APK를 함께 게시할 때만 이전 APK를 보관한다(macOS만 게시하면 그대로 둔다).
    existing_apks = sorted(p for p in dist.glob("NotchBridge_v*.apk") if p.is_file()) if apk else []
    if apk and ((dist / apk.name).exists() or (old / apk.name).exists()):
        raise FileExistsError("Android Companion identity already published")
    for previous_apk in existing_apks:
        if (old / previous_apk.name).exists():
            raise FileExistsError(f"archive collision: {previous_apk.name}")
    incoming = dist / (staged.name + ".incoming")
    next_manifest = dist / (MANIFEST + ".incoming")
    previous_manifest = dist / MANIFEST
    manifest_backup = dist / (MANIFEST + ".backup")
    if incoming.exists() or next_manifest.exists() or manifest_backup.exists():
        raise FileExistsError("incomplete prior publication requires inspection")
    previous = json.loads(previous_manifest.read_text()) if previous_manifest.exists() else None
    state = {
        "package_name": staged.name,
        "previous_packages": [p.name for p in existing],
        "apk_name": apk.name if apk else None,
        "previous_apks": [p.name for p in existing_apks],
        "had_manifest": previous is not None,
        "moved": [],
        "archived_manifests": [],
    }
    write_journal(dist, state)
    try:
        old.mkdir(exist_ok=True)
        shutil.copyfile(staged, incoming)
        if digest(incoming) != metadata["sha256"]:
            raise ValueError("staged package hash mismatch")
        if apk:
            incoming_apk = dist / (apk.name + ".incoming")
            shutil.copyfile(apk, incoming_apk)
            if digest(incoming_apk) != metadata["android"]["sha256"]:
                raise ValueError("staged APK hash mismatch")
        next_manifest.write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + "\n")
        for package in existing:
            if previous and previous.get("package_name") == package.name:
                target = archived_manifest(old, package.name)
                state["archived_manifests"].append(target.name)
                write_journal(dist, state)
                shutil.copyfile(previous_manifest, target)
            state["moved"].append(package.name)
            write_journal(dist, state)
            os.rename(package, old / package.name)
        for previous_apk in existing_apks:
            state["moved"].append(previous_apk.name)
            write_journal(dist, state)
            os.rename(previous_apk, old / previous_apk.name)
        os.rename(incoming, current)
        if apk:
            os.rename(dist / (apk.name + ".incoming"), dist / apk.name)
            if digest(dist / apk.name) != metadata["android"]["sha256"]:
                raise ValueError("published APK hash mismatch")
        if previous_manifest.exists():
            os.rename(previous_manifest, manifest_backup)
        os.rename(next_manifest, previous_manifest)
        if digest(current) != metadata["sha256"]:
            raise ValueError("published package hash mismatch")
        if json.loads(previous_manifest.read_text())["sha256"] != metadata["sha256"]:
            raise ValueError("published manifest mismatch")
        manifest_backup.unlink(missing_ok=True)
        (dist / JOURNAL).unlink()
    except BaseException:
        rollback(dist, state)
        raise


if __name__ == "__main__":
    if sys.argv[1:2] == ["--recover"] and len(sys.argv) == 3:
        recover(sys.argv[2])
    elif len(sys.argv) in (4, 5):
        publish(*sys.argv[1:])
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(64)
