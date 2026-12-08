#!/bin/zsh
# NotchBridge Android Release 서명키 관리.
#
# 서명키는 앱의 영구 신원이다 — 잃어버리면 Galaxy에 설치된 앱을 지우지 않고는 업데이트할 수 없다.
#   위치:   ~/Library/Application Support/NotchBridge/signing/release.jks (저장소 밖)
#   암호:   macOS 로그인 키체인 (service "NotchBridge.Android.Release", account "store-password")
#           저장소·로그·명령줄 인자에 남기지 않는다.
#
# 사용:
#   notchbridge-keystore.sh init                 최초 1회 생성(이미 있으면 거부)
#   notchbridge-keystore.sh info                 인증서 SHA-256 지문
#   notchbridge-keystore.sh backup <폴더>         키 파일 복사 + 암호 복원 안내
#   notchbridge-keystore.sh restore <release.jks> 백업한 키를 원래 위치로(암호는 대화형으로 키체인에 저장)
set -euo pipefail

KEY_DIR="${NOTCHBRIDGE_SIGNING_DIR:-$HOME/Library/Application Support/NotchBridge/signing}"
KEYSTORE="$KEY_DIR/release.jks"
ALIAS="notchbridge"
SERVICE="NotchBridge.Android.Release"
ACCOUNT="store-password"
JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
KEYTOOL="$JAVA_HOME/bin/keytool"

die() { print -u2 "오류: $*"; exit 1; }

read_password() {
  security find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w 2>/dev/null
}

case "${1:-}" in
  init)
    [[ -x "$KEYTOOL" ]] || die "keytool이 없습니다 ($KEYTOOL). JAVA_HOME을 확인하세요."
    [[ ! -e "$KEYSTORE" ]] || die "서명키가 이미 있습니다: $KEYSTORE — 덮어쓰지 않습니다."
    if read_password >/dev/null; then
      die "키체인에 암호 항목이 이미 있습니다($SERVICE). 키 파일 없이 암호만 남은 상태 — 백업에서 restore하세요."
    fi
    mkdir -p "$KEY_DIR"
    chmod 700 "$KEY_DIR"
    PASSWORD="$(openssl rand -base64 30 | tr -d '/+=' | cut -c1-32)"
    # 암호를 명령줄 인자 대신 표준 입력(security -i)과 환경 변수(keytool :env)로만 넘긴다.
    print -r -- "add-generic-password -s $SERVICE -a $ACCOUNT -l \"NotchBridge Android release keystore\" -w $PASSWORD" | security -i >/dev/null
    NB_STORE_PASS="$PASSWORD" "$KEYTOOL" -genkeypair -v -noprompt \
      -storetype JKS -keystore "$KEYSTORE" -alias "$ALIAS" \
      -keyalg RSA -keysize 4096 -sigalg SHA256withRSA -validity 10950 \
      -dname "CN=NotchBridge, OU=NixusLab, O=NixusLab, C=KR" \
      -storepass:env NB_STORE_PASS -keypass:env NB_STORE_PASS >/dev/null 2>&1 \
      || { security delete-generic-password -s "$SERVICE" -a "$ACCOUNT" >/dev/null 2>&1; rm -f "$KEYSTORE"; die "keytool 생성 실패"; }
    chmod 600 "$KEYSTORE"
    unset PASSWORD
    print "서명키를 만들었습니다: $KEYSTORE"
    "$0" info
    print "지금 백업하세요: $0 backup <외장 디스크 등 안전한 폴더>"
    ;;
  info)
    [[ -f "$KEYSTORE" ]] || die "서명키가 없습니다. 먼저 init 하세요."
    PASSWORD="$(read_password)" || die "키체인에서 암호를 읽지 못했습니다($SERVICE)."
    NB_STORE_PASS="$PASSWORD" "$KEYTOOL" -list -v -keystore "$KEYSTORE" -alias "$ALIAS" -storepass:env NB_STORE_PASS 2>/dev/null \
      | grep -E "SHA256:" | head -1 | sed -E 's/.*SHA256: //; s/://g' | tr 'a-f' 'A-F'
    ;;
  backup)
    [[ -n "${2:-}" ]] || die "백업 폴더를 지정하세요."
    [[ -f "$KEYSTORE" ]] || die "서명키가 없습니다."
    mkdir -p "$2"
    DEST="$2/notchbridge-release-$(date +%Y%m%d).jks"
    [[ ! -e "$DEST" ]] || die "같은 이름의 백업이 있습니다: $DEST"
    cp "$KEYSTORE" "$DEST"
    chmod 600 "$DEST"
    print "키 파일을 복사했습니다: $DEST"
    print "암호는 키체인 항목 '$SERVICE'(계정 $ACCOUNT)에 있습니다. 키체인 접근 앱에서 확인해 키 파일과 다른 곳(암호 관리자 등)에 보관하세요."
    ;;
  restore)
    [[ -f "${2:-}" ]] || die "복원할 release.jks 경로를 지정하세요."
    [[ ! -e "$KEYSTORE" ]] || die "이미 서명키가 있습니다: $KEYSTORE"
    mkdir -p "$KEY_DIR"; chmod 700 "$KEY_DIR"
    cp "$2" "$KEYSTORE"; chmod 600 "$KEYSTORE"
    if ! read_password >/dev/null; then
      print "키스토어 암호를 키체인에 저장합니다(입력은 화면에 보이지 않습니다)."
      security add-generic-password -s "$SERVICE" -a "$ACCOUNT" -l "NotchBridge Android release keystore" -w
    fi
    "$0" info
    ;;
  *)
    sed -n 2,14p "$0" | sed 's/^# \{0,1\}//'
    exit 64
    ;;
esac
