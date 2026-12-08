#!/usr/bin/env python3
"""개인용 Windows 설치 파일의 사전 설정(notchbridge.provisioning/v1) 검사·요약·찾기 — 빌드 도구용.

사전 설정에는 1회용 등록 비밀이 들어 있다. 이 도구는 비밀을 출력하거나 다른 파일에 옮기지 않는다.

  windows_provisioning.py check <json>                         유효하면 대상 Mac 이름(설치 프로그램 표시용으로 정리)을 출력, 아니면 종료 코드 1
  windows_provisioning.py summary <json> <installer> <sign> <cert>  비밀을 뺀 personal-info.json 내용 출력
  windows_provisioning.py latest <dir>                         만료 전 사전 설정 중 가장 최근 파일 경로(없으면 종료 코드 3)

형식 규칙은 Rust `nb_remote::provision`과 같다(스키마·정책·지문·등록 ID·비밀 길이·유효기간 14일 이하).
"""
import base64
import hashlib
import json
from pathlib import Path
import re
import sys
import time

SCHEMA = "notchbridge.provisioning/v1"
MAX_LIFETIME = 14 * 24 * 3600


def load(path, now=None):
    now = int(time.time()) if now is None else now
    data = json.loads(Path(path).read_text())
    if data.get("schema") != SCHEMA or data.get("policy") != "single-target":
        raise ValueError("schema")
    target = data["target"]
    if not re.fullmatch(r"[0-9A-F]{64}", target.get("fingerprint", "")):
        raise ValueError("target.fingerprint")
    alias = target.get("alias", "")
    if not alias.strip() or len(alias) > 64 or any(ord(c) < 32 for c in alias):
        raise ValueError("target.alias")
    if not isinstance(target.get("port"), int) or not 0 < target["port"] < 65536:
        raise ValueError("target.port")
    enrollment = data["enrollment"]
    if not re.fullmatch(r"[0-9a-f]{32}", enrollment.get("id", "")):
        raise ValueError("enrollment.id")
    if len(base64.b64decode(enrollment.get("secret", ""), validate=True)) != 32:
        raise ValueError("enrollment.secret")
    created, expires = int(data["created_at"]), int(data["expires_at"])
    if expires <= created or expires - created > MAX_LIFETIME:
        raise ValueError("expires_at")
    if now >= expires:
        raise ValueError("expired")
    return data


def display_alias(alias):
    """NSIS 정의·문구에 넣을 수 있게 따옴표·$·백틱·역슬래시를 뺀다."""
    return re.sub(r'["$`\\\r\n]', "", alias).strip() or "MacBook Pro"


def summary(path, installer, sign_status, cert):
    data = load(path)
    t = data["target"]
    installer = Path(installer)
    return {
        "kind": "personal-provisioned-installer",
        "installer": installer.name,
        "sha256": hashlib.sha256(installer.read_bytes()).hexdigest(),
        "size": installer.stat().st_size,
        "target_alias": t["alias"],
        "target_fingerprint_short": f"{t['fingerprint'][:4]} {t['fingerprint'][4:8]}",
        "enrollment_id": data["enrollment"]["id"],
        "expires_at": data["expires_at"],
        "remote": bool(data.get("remote")),
        "signing_status": sign_status,
        "signing_cert_sha256": cert or None,
        "trusted_by_default": False,
        "note": "1회용 등록 비밀이 들어 있다 — 지정된 PC 한 대에만 쓰고 공유하지 않는다. 비밀 값은 이 요약에 없다.",
    }


def latest(directory, now=None):
    best = None
    for p in Path(directory).glob("*.json"):
        try:
            data = load(p, now)
        except (ValueError, KeyError, json.JSONDecodeError, OSError, TypeError):
            continue
        if best is None or data["created_at"] > best[0]:
            best = (data["created_at"], p)
    return best[1] if best else None


def main(argv):
    cmd = argv[0] if argv else ""
    try:
        if cmd == "check" and len(argv) == 2:
            print(display_alias(load(argv[1])["target"]["alias"]))
        elif cmd == "summary" and len(argv) == 5:
            print(json.dumps(summary(*argv[1:5]), ensure_ascii=False, indent=1))
        elif cmd == "latest" and len(argv) == 2:
            found = latest(argv[1])
            if not found:
                return 3
            print(found)
        else:
            print(__doc__, file=sys.stderr)
            return 64
    except (ValueError, KeyError, json.JSONDecodeError, OSError, TypeError) as e:
        print(f"[provisioning] 사용할 수 없음: {type(e).__name__} {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
