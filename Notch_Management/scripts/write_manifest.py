#!/usr/bin/env python3
"""Write release.json for a staged package.

Usage: write_manifest.py <package.zip> <release.json> <repo-root> <App.app> [<companion.apk> <apk-info.json>]
                         [--windows <NotchBridge_Windows.zip> <windows-info.json>]

v0.1.3: 플랫폼별 서명 상태를 따로 기록한다(platforms.macos / platforms.windows). 서명 인증서는 이름(개인 이메일 포함)이
아니라 SHA-256 지문으로만 남긴다.

Version and build come from the bundle's Info.plist, which Xcode generates from
MARKETING_VERSION / CURRENT_PROJECT_VERSION — the single source of truth.
"""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone

# Uncommitted source that the build can contain. Untracked files elsewhere
# (dist/, qa/, local zips) are artifacts, not inputs.
SOURCE_PATHS = ["Notch_Management", "Dust_Desktop_Pet", "NotchBridge_Android", "NotchBridge_Shared",
                "NotchBridge_MacHelper", "NotchBridge_Windows", "NotchBridge_Relay", "Cargo.toml", "Cargo.lock"]
MAC_HELPER = "Contents/MacOS/notchbridge-remote"
REMOTE_SIGNAL_PROTOCOL = 1
NOTCHBRIDGE_FEATURE = "NotchBridge"
NOTCHBRIDGE_PROTOCOL = "2.2"


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args])


def source_snapshot(root):
    """Hash of tracked changes plus untracked source files — identifies a dirty build."""
    value = hashlib.sha256(git(root, "diff", "--binary", "HEAD", "--", *SOURCE_PATHS))
    untracked = git(root, "ls-files", "--others", "--exclude-standard", "-z", "--", *SOURCE_PATHS)
    for name in sorted(filter(None, untracked.split(b"\0"))):
        value.update(name + b"\0" + hashlib.sha256((Path(root) / name.decode()).read_bytes()).digest())
    return value.hexdigest()


def signing_status(app):
    result = subprocess.run(["codesign", "-dv", str(app)], capture_output=True, text=True)
    if result.returncode != 0:
        return "unsigned"
    return "adhoc" if "Signature=adhoc" in result.stderr else "signed"


def file_sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def codesign_details(path):
    """CDHash·Team ID·리프 인증서 SHA-256(이름은 기록하지 않는다). 서명이 없으면 None 값."""
    result = subprocess.run(["codesign", "-dvvv", str(path)], capture_output=True, text=True)
    text = result.stderr
    cdhash = re.search(r"^CDHash=([0-9a-f]+)", text, re.M)
    team = re.search(r"^TeamIdentifier=(\S+)", text, re.M)
    cert_sha = None
    if result.returncode == 0 and "Signature=adhoc" not in text:
        with tempfile.TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "cert"
            subprocess.run(["codesign", "-d", f"--extract-certificates={prefix}", str(path)], capture_output=True)
            leaf = Path(f"{prefix}0")
            if leaf.exists():
                cert_sha = hashlib.sha256(leaf.read_bytes()).hexdigest().upper()
    return {"cdhash": cdhash.group(1) if cdhash else None,
            "team_identifier": team.group(1) if team and team.group(1) != "not" else None,
            "signing_cert_sha256": cert_sha}


def toolchain():
    def first_line(*cmd):
        try:
            return subprocess.run(list(cmd), capture_output=True, text=True, timeout=20).stdout.strip().splitlines()[0]
        except (OSError, IndexError, subprocess.SubprocessError):
            return None
    return {"xcode": first_line("xcodebuild", "-version"), "swift": first_line("swift", "--version"),
            "rustc": first_line("rustc", "--version")}


def macos_section(package, app):
    section = {"package_name": package.name, "sha256": file_sha256(package),
               "signing_status": signing_status(app), **codesign_details(app)}
    helper = app / MAC_HELPER
    if helper.exists():
        section["remote_helper"] = {"path": MAC_HELPER, "sha256": file_sha256(helper),
                                    "signing_status": signing_status(helper)}
    else:
        section["remote_helper"] = None
    return section


def windows_section(package, info_path):
    """NotchBridge for Windows — 실제 서명 결과만 기록한다.

    - signing_status: "unsigned" | "self-signed"(개인용 자체 서명 — Windows 기본 신뢰 아님) | "signed"(신뢰된 발급기관).
    - self-signed를 signed로, 또는 Windows 기본 신뢰로 기록하지 않는다. 서명했다면 인증서 SHA-256이 있어야 한다.
    - 패키지는 단일 설치 파일(package_kind "installer"). 예전 형식(zip + installer 항목)도 검사한다.
    """
    info = json.loads(Path(info_path).read_text())
    if Path(package).name != info["package_name"]:
        raise ValueError("Windows package name mismatch")
    if file_sha256(package) != info["sha256"]:
        raise ValueError("Windows package SHA-256 mismatch")
    status = info.get("signing_status")
    if status not in ("unsigned", "self-signed", "signed"):
        raise ValueError("Windows signing_status must be unsigned, self-signed or signed")
    if status != "unsigned" and not re.fullmatch(r"[0-9A-F]{64}", info.get("signing_cert_sha256") or ""):
        raise ValueError("a signed Windows package needs its certificate SHA-256")
    if status != "signed" and info.get("trusted_by_default"):
        raise ValueError("only a trusted-CA signature can be trusted by Windows by default")
    if info.get("provisioned"):
        raise ValueError("a provisioned (personal) installer is never part of the release manifest")
    installer = info.get("installer", "not_built" if info.get("package_kind") != "installer" else None)
    if isinstance(installer, dict):
        # 예전 형식: 설치 프로그램은 zip 옆에 있어야 하고, 기록한 해시·서명 상태가 실제와 같아야 한다.
        setup = Path(package).parent / installer["name"]
        if not setup.is_file() or file_sha256(setup) != installer["sha256"]:
            raise ValueError("Windows installer missing or SHA-256 mismatch")
        if installer.get("signing_status") not in ("unsigned", "self-signed", "signed"):
            raise ValueError("Windows installer signing_status must be unsigned, self-signed or signed")
        if installer["signing_status"] != "unsigned" and not re.fullmatch(r"[0-9A-F]{64}", installer.get("signing_cert_sha256") or ""):
            raise ValueError("a signed Windows installer needs its certificate SHA-256")
        installer = {**installer, "size": setup.stat().st_size}
    elif installer not in ("not_built", None):
        raise ValueError("Windows installer must be an object or not_built")
    section = {**info, "package_size": Path(package).stat().st_size, "runtime_verified_on_windows": False}
    if installer is not None:
        section["installer"] = installer
    return section


def build_manifest(package, root, app):
    bundle = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = str(bundle["CFBundleShortVersionString"])
    bundle_build = str(bundle["CFBundleVersion"])
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError(f"CFBundleShortVersionString must be MAJOR.MINOR.PATCH: {version}")
    if not re.fullmatch(r"[1-9]\d*", bundle_build):
        raise ValueError(f"CFBundleVersion must be a positive integer: {bundle_build}")
    build = int(bundle_build)
    identity = f"v{version}_B{build}"
    if package.name != f"NotchManager_{identity}.zip":
        raise ValueError("package name does not match bundle identity")
    dirty = bool(git(root, "status", "--porcelain", "-uall"))
    return {
        "schema_version": 1, "application": "NotchManager", "version": version, "build": build,
        "release_identity": identity, "git_commit": git(root, "rev-parse", "HEAD").decode().strip(),
        "working_tree_dirty": dirty,
        "source_snapshot_sha256": source_snapshot(root) if dirty else None,
        "built_at": datetime.now(timezone.utc).isoformat(),
        "package_name": package.name, "sha256": hashlib.sha256(package.read_bytes()).hexdigest(),
        "package_size": package.stat().st_size,
        "signing_status": signing_status(app),
        "validation_status": "bundle, signature and zip structure verified",
        "platforms": {"macos": macos_section(package, app)},
        "protocols": {"localsend": NOTCHBRIDGE_PROTOCOL, "remote_signal": REMOTE_SIGNAL_PROTOCOL},
        "compatibility": {"android_companion": ">=0.1.1 (LocalSend 2.x)", "windows_agent": "0.1.3"},
        "build_toolchain": toolchain(),
    }


def android_section(apk, info_path, identity=None):
    """Android Companion 산출물 — 이름·해시·서명 인증서 지문을 함께 기록한다(비밀은 기록하지 않는다).

    이름: v0.1.3_B3부터 릴리스 식별자 NotchBridge_Android_<identity>.apk(apk-info.json의 release_identity, 내부 versionCode와 별개).
    release_identity가 없는 예전 apk-info는 예전 이름 NotchBridge_v<versionName>_B<versionCode>.apk만 받는다.
    identity를 주면 APK의 릴리스 식별자가 이 manifest의 식별자와 같아야 한다(다른 빌드용 APK를 섞지 않는다)."""
    info = json.loads(Path(info_path).read_text())
    name = info["package_name"]
    release_id = info.get("release_identity")
    if release_id:
        if not re.fullmatch(r"v\d+\.\d+\.\d+_B[1-9]\d*", release_id):
            raise ValueError(f"APK release identity format: {release_id!r}")
        if identity and release_id != identity:
            raise ValueError(f"APK release identity {release_id} != {identity}")
        expected = f"NotchBridge_Android_{release_id}.apk"
    else:
        expected = f"NotchBridge_v{info['version_name']}_B{info['version_code']}.apk"
    if Path(apk).name != name or name != expected:
        raise ValueError(f"APK name mismatch: {Path(apk).name} / {name} / {expected}")
    if not re.fullmatch(r"[0-9A-F]{64}", info["signing_cert_sha256"]):
        raise ValueError("signing certificate SHA-256 must be 64 uppercase hex characters")
    return {
        "package_name": name, "sha256": hashlib.sha256(Path(apk).read_bytes()).hexdigest(),
        "package_size": Path(apk).stat().st_size, "application_id": info["application_id"],
        "release_identity": release_id,
        "version_name": info["version_name"], "version_code": int(info["version_code"]),
        "min_sdk": info.get("min_sdk"), "target_sdk": info.get("target_sdk"),
        "signing_cert_sha256": info["signing_cert_sha256"],
        "signature_schemes": info.get("signature_schemes"), "pin_status": info.get("pin_status"),
    }


if __name__ == "__main__":
    args = sys.argv[1:]
    windows = None
    if "--windows" in args:
        at = args.index("--windows")
        windows = (Path(args[at + 1]), Path(args[at + 2]))
        args = args[:at] + args[at + 3:]
    package, manifest, root, app = map(Path, args[:4])
    data = build_manifest(package, root, app)
    if len(args) == 6:
        data["notchbridge"] = {"feature": NOTCHBRIDGE_FEATURE, "protocol_version": NOTCHBRIDGE_PROTOCOL}
        data["android"] = android_section(Path(args[4]), Path(args[5]), data["release_identity"])
    if windows:
        data["platforms"]["windows"] = windows_section(*windows)
    manifest.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
