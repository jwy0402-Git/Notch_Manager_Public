#!/bin/zsh
# NotchBridge for Windows — 개인용 자체 서명(Authenticode) 키 관리·서명·검증 (v0.1.3 Build 1, 사용자 결정: 개인용 자체 서명).
#
# 자체 서명은 "서명이 있다"는 사실일 뿐, Windows가 기본으로 신뢰하지 않는다. 신뢰하려면 그 PC에서 공개 인증서(.cer)를
# 사용자가 직접 가져와야 하고(OS 확인 창), SmartScreen 평판과도 무관하다. 그래서 manifest에는 "self-signed"로만 쓰고
# 신뢰된 정식 서명으로 보고하지 않는다. 설치 프로그램이 인증서를 몰래 넣지 않는다.
#
#   위치:  ~/Library/Application Support/NotchBridge/signing/windows-codesign.{key.pem,cert.pem,cer} (저장소 밖)
#   암호:  macOS 로그인 키체인 (service "NotchBridge.Windows.CodeSigning", account "key-password")
#          저장소·로그·명령줄 인자에 남기지 않는다(stdin·/dev/fd로만 넘긴다).
#   Windows Agent의 TLS 키와는 별개다(혼용하지 않는다).
#
# 사용:
#   notchbridge-windows-signing.sh init            최초 1회 생성(이미 있으면 거부 — 인증서 자동 교체 금지)
#   notchbridge-windows-signing.sh status          있으면 "ready <지문>", 없으면 "missing"(종료 코드 3)
#   notchbridge-windows-signing.sh info            인증서 SHA-256 지문(대문자 hex)
#   notchbridge-windows-signing.sh sign <파일>     그 자리에서 서명(타임스탬프는 NOTCH_WINDOWS_TSA가 있을 때만 — 외부 호출)
#   notchbridge-windows-signing.sh verify <파일>   자체 인증서를 신뢰 기준으로 서명 검증
#   notchbridge-windows-signing.sh export-cer <폴더>  배포용 공개 인증서(.cer) 복사
set -euo pipefail

KEY_DIR="${NOTCHBRIDGE_SIGNING_DIR:-$HOME/Library/Application Support/NotchBridge/signing}"
KEY="$KEY_DIR/windows-codesign.key.pem"
CERT="$KEY_DIR/windows-codesign.cert.pem"
CER="$KEY_DIR/windows-codesign.cer"
SERVICE="${NOTCHBRIDGE_WINDOWS_SIGNING_SERVICE:-NotchBridge.Windows.CodeSigning}"
ACCOUNT="key-password"
OPENSSL="${NOTCH_OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
OSSLSIGNCODE="${NOTCH_OSSLSIGNCODE:-$(command -v osslsigncode || true)}"

die() { print -u2 "오류: $*"; exit "${2:-1}"; }
read_password() { security find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w 2>/dev/null; }
fingerprint() { "$OPENSSL" x509 -in "$CERT" -noout -fingerprint -sha256 | sed -E 's/.*=//; s/://g' | tr 'a-f' 'A-F'; }

case "${1:-}" in
  init)
    [[ -x "$OPENSSL" ]] || die "OpenSSL 3이 없습니다($OPENSSL)."
    [[ ! -e "$KEY" && ! -e "$CERT" ]] || die "Windows 서명 키가 이미 있습니다: $KEY_DIR — 덮어쓰지 않습니다."
    if read_password >/dev/null; then
      die "키체인에 암호 항목이 이미 있습니다($SERVICE). 키 파일 없이 암호만 남은 상태 — 백업에서 복원하세요."
    fi
    mkdir -p "$KEY_DIR"; chmod 700 "$KEY_DIR"
    PASSWORD="$("$OPENSSL" rand -base64 30 | tr -d '/+=' | cut -c1-32)"
    print -r -- "add-generic-password -s $SERVICE -a $ACCOUNT -l \"NotchBridge Windows code signing key\" -w $PASSWORD" | security -i >/dev/null
    CNF="$(mktemp)"
    cat > "$CNF" <<'CONF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = NotchBridge Personal Code Signing
O = NotchManager (personal)
C = KR
[ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CONF
    if ! NB_KEY_PASS="$PASSWORD" "$OPENSSL" req -x509 -newkey rsa:3072 -sha256 -days 3650 -config "$CNF" \
         -keyout "$KEY" -out "$CERT" -passout env:NB_KEY_PASS >/dev/null 2>&1; then
      rm -f "$CNF" "$KEY" "$CERT"
      security delete-generic-password -s "$SERVICE" -a "$ACCOUNT" >/dev/null 2>&1 || true
      die "인증서 생성 실패"
    fi
    rm -f "$CNF"
    "$OPENSSL" x509 -in "$CERT" -outform der -out "$CER"
    chmod 600 "$KEY"; chmod 644 "$CERT" "$CER"
    unset PASSWORD
    print "Windows 자체 서명 키를 만들었습니다: $KEY_DIR"
    print "지문 $(fingerprint)"
    ;;
  status)
    if [[ -f "$KEY" && -f "$CERT" ]] && read_password >/dev/null; then print "ready $(fingerprint)"; else print missing; exit 3; fi
    ;;
  info)
    [[ -f "$CERT" ]] || die "서명 인증서가 없습니다. 먼저 init 하세요."
    fingerprint
    ;;
  sign)
    FILE="${2:?usage: sign <file>}"
    [[ -x "$OSSLSIGNCODE" ]] || die "osslsigncode가 없습니다(brew install osslsigncode)."
    [[ -f "$KEY" && -f "$CERT" ]] || die "서명 키가 없습니다. 먼저 init 하세요." 3
    PASSWORD="$(read_password)" || die "키체인에서 서명 키 암호를 읽지 못했습니다($SERVICE)."
    [[ -n "$PASSWORD" ]] || die "키체인의 서명 키 암호가 비어 있습니다($SERVICE)."
    TMP="$FILE.signing"
    rm -f "$TMP"
    TSA=()
    [[ -n "${NOTCH_WINDOWS_TSA:-}" ]] && TSA=(-ts "$NOTCH_WINDOWS_TSA")
    # 암호는 명령줄 인자로 넘기지 않는다. osslsigncode(OpenSSL 4)의 암호화 키 읽기는 암호 전달이 불안정해서(같은 명령이 성공·실패를
    # 오감 — 2026-11-12 재현), OpenSSL로 키를 사용자 전용 임시 폴더(0700)에 풀어 쓰고 서명 직후 지운다. 보관본은 계속 암호화돼 있다.
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/nb-winsign.XXXXXX")"
    trap 'rm -rf "$WORK"' EXIT
    chmod 700 "$WORK"
    print -rn -- "$PASSWORD" > "$WORK/pass"
    unset PASSWORD
    chmod 600 "$WORK/pass"
    # -passin file:/pass: 는 이 환경(OpenSSL 3.6)에서 같은 입력으로도 실패해 표준 입력으로 넘긴다(2026-11-12 재현: stdin만 결정적).
    "$OPENSSL" pkey -in "$KEY" -passin stdin -out "$WORK/key.pem" < "$WORK/pass" 2>/dev/null || { rm -rf "$WORK"; die "서명 키를 열지 못했습니다(암호 불일치?)"; }
    rm -f "$WORK/pass"
    chmod 600 "$WORK/key.pem"
    # osslsigncode 출력에는 키·암호가 없다 — 실패하면 끝부분을 보여 준다.
    if ! LOG="$("$OSSLSIGNCODE" sign -certs "$CERT" -key "$WORK/key.pem" -h sha256 \
          -n "NotchBridge for Windows" "${TSA[@]}" -in "$FILE" -out "$TMP" 2>&1)"; then
      rm -rf "$WORK"; rm -f "$TMP"
      print -u2 -r -- "$LOG" | tail -4
      die "서명 실패: ${FILE:t}"
    fi
    rm -rf "$WORK"
    mv -f "$TMP" "$FILE"
    ;;
  verify)
    FILE="${2:?usage: verify <file>}"
    [[ -x "$OSSLSIGNCODE" ]] || die "osslsigncode가 없습니다."
    OUT="$("$OSSLSIGNCODE" verify -CAfile "$CERT" -in "$FILE" 2>&1 || true)"
    print -r -- "$OUT" | grep -q "Signature verification: ok" || { print -u2 -r -- "$OUT" | tail -5; die "서명 검증 실패: ${FILE:t}"; }
    print "verified ${FILE:t}"
    ;;
  export-cer)
    DEST="${2:?usage: export-cer <dir>}"
    [[ -f "$CER" ]] || die "공개 인증서가 없습니다."
    mkdir -p "$DEST"
    cp "$CER" "$DEST/NotchBridge_Personal_CodeSigning.cer"
    ;;
  *)
    sed -n 2,20p "$0" | sed 's/^# \{0,1\}//' >&2
    exit 64
    ;;
esac
