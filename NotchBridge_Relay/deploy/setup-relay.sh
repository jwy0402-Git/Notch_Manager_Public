#!/usr/bin/env bash
# notchbridge-relay 설치 — 사용자가 **자기 서버**(Ubuntu 22.04/24.04, 예: Oracle Cloud Always Free VM)에서 직접 실행한다.
# Claude·빌드 스크립트는 이 스크립트를 원격에서 실행하지 않는다(외부 서비스 배포는 사용자 결정).
#
# 사용:  sudo bash setup-relay.sh --public-ip <공인 IPv4> --source <relay-source.tar.gz> [--signal-port 8443] [--relay-ports 49160-49200]
#        sudo bash setup-relay.sh --status        (상태·클라이언트 설정 다시 보기)
#
# 하는 일:
#   1) 빌드 도구·Rust(빌드 전용 사용자 nbbuild의 홈)로 notchbridge-relay를 소스에서 빌드(--locked) → /usr/local/bin
#   2) 서비스 사용자 nbrelay, /etc/notchbridge-relay/relay.env(0600: TURN 비밀·접근 키 무작위 생성, 이미 있으면 유지)
#   3) 자체 서명 TLS 인증서(10년, 공인 IP를 SAN에) — 이미 있으면 유지(클라이언트의 인증서 고정값이 바뀌지 않게)
#   4) 서버 OS 방화벽(iptables)에 이 서비스 포트만 허용 + 저장, systemd 서비스 시작
#   5) 클라이언트에 넣을 값 출력: 서버 주소·인증서 SHA-256·접근 키
# 하지 않는 일: 클라우드 콘솔의 보안 목록(VCN Security List) 변경 — 사용자가 콘솔에서 직접 연다(README).
set -euo pipefail

SIGNAL_PORT=8443
RELAY_PORTS="49160-49200"
PUBLIC_IP=""
SOURCE=""
STATUS_ONLY=false
ETC=/etc/notchbridge-relay

die() { echo "[relay] $*" >&2; exit 1; }

while (($#)); do
  case "$1" in
    --public-ip) PUBLIC_IP="${2:?}"; shift 2 ;;
    --source) SOURCE="${2:?}"; shift 2 ;;
    --signal-port) SIGNAL_PORT="${2:?}"; shift 2 ;;
    --relay-ports) RELAY_PORTS="${2:?}"; shift 2 ;;
    --status) STATUS_ONLY=true; shift ;;
    *) die "알 수 없는 옵션: $1" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "sudo로 실행하세요"

print_client_settings() {
  # shellcheck disable=SC1091
  source "$ETC/relay.env"
  local pin
  pin="$(openssl x509 -in "$ETC/tls/cert.pem" -outform DER | openssl dgst -sha256 -hex | awk '{print $NF}')"
  echo
  echo "=== 클라이언트(Mac NotchManager · Windows NotchBridge) 설정 ==="
  echo "원격 서버 주소       : wss://${NB_PUBLIC_IP}:${NB_SIGNAL_PORT}/v1/signal"
  echo "서버 인증서 SHA-256  : ${pin}"
  echo "접근 키              : sudo cat $ETC/access-key.txt  (화면 공유·채팅에 붙이지 마세요)"
  echo
  systemctl --no-pager --lines=0 status notchbridge-relay || true
}

if $STATUS_ONLY; then
  print_client_settings
  exit 0
fi

[[ "$PUBLIC_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--public-ip <공인 IPv4>가 필요합니다(클라우드 콘솔의 인스턴스 공인 IP)"
[[ -f "$SOURCE" ]] || die "--source <relay-source.tar.gz>가 필요합니다(README §3)"
[[ "$RELAY_PORTS" =~ ^[0-9]+-[0-9]+$ ]] || die "--relay-ports MIN-MAX"
. /etc/os-release
[[ "${ID:-}" == ubuntu ]] || die "Ubuntu 22.04/24.04만 지원합니다(현재: ${PRETTY_NAME:-?})"

echo "[relay] 1/5 빌드 도구"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q build-essential pkg-config curl ca-certificates openssl iptables-persistent

# 메모리가 적은 인스턴스(VM.Standard.E2.1.Micro 1GB)는 빌드 중 메모리가 모자라므로 스왑을 만든다.
if (( $(awk '/MemTotal/ {print $2}' /proc/meminfo) < 3000000 )) && ! swapon --show | grep -q /swapfile-nb; then
  echo "[relay]   메모리가 적어 2GB 스왑(/swapfile-nb)을 만듭니다"
  fallocate -l 2G /swapfile-nb && chmod 600 /swapfile-nb && mkswap /swapfile-nb >/dev/null && swapon /swapfile-nb
  grep -q swapfile-nb /etc/fstab || echo '/swapfile-nb none swap sw 0 0' >> /etc/fstab
fi

echo "[relay] 2/5 빌드(빌드 전용 사용자 nbbuild — 처음에는 수십 분 걸릴 수 있음)"
id nbbuild >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/nbbuild --shell /usr/sbin/nologin nbbuild
install -d -o nbbuild -g nbbuild /var/lib/nbbuild/src
rm -rf /var/lib/nbbuild/src/*
tar -xzf "$SOURCE" -C /var/lib/nbbuild/src
chown -R nbbuild:nbbuild /var/lib/nbbuild/src
sudo -u nbbuild -H bash -c '
  set -euo pipefail
  if [[ ! -x "$HOME/.cargo/bin/cargo" ]]; then
    curl --proto "=https" --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable --no-modify-path
  fi
  cd "$HOME/src"
  "$HOME/.cargo/bin/cargo" build --release --locked -p notchbridge-relay -j 2
'
install -m 0755 /var/lib/nbbuild/src/target/release/notchbridge-relay /usr/local/bin/notchbridge-relay

echo "[relay] 3/5 서비스 사용자·비밀·인증서"
id nbrelay >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin nbrelay
install -d -m 0750 -o root -g nbrelay "$ETC" "$ETC/tls"
if [[ ! -f "$ETC/access-key.txt" ]]; then
  ( umask 077; openssl rand -hex 24 > "$ETC/access-key.txt" )
fi
TURN_SECRET=""
[[ -f "$ETC/relay.env" ]] && TURN_SECRET="$(sed -n 's/^NB_TURN_SECRET=//p' "$ETC/relay.env")"
[[ ${#TURN_SECRET} -ge 32 ]] || TURN_SECRET="$(openssl rand -hex 32)"
( umask 077
  cat > "$ETC/relay.env" <<ENV
NB_TURN_SECRET=${TURN_SECRET}
NB_ACCESS_KEY=$(cat "$ETC/access-key.txt")
NB_PUBLIC_IP=${PUBLIC_IP}
NB_SIGNAL_PORT=${SIGNAL_PORT}
NB_RELAY_PORTS=${RELAY_PORTS}
ENV
)
chown root:nbrelay "$ETC/relay.env" && chmod 0640 "$ETC/relay.env"
chmod 0600 "$ETC/access-key.txt"
if [[ ! -f "$ETC/tls/cert.pem" ]]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
    -subj "/CN=notchbridge-relay" -addext "subjectAltName=IP:${PUBLIC_IP}" \
    -keyout "$ETC/tls/key.pem" -out "$ETC/tls/cert.pem" 2>/dev/null
fi
chown root:nbrelay "$ETC/tls/key.pem" "$ETC/tls/cert.pem"
chmod 0640 "$ETC/tls/key.pem"; chmod 0644 "$ETC/tls/cert.pem"

echo "[relay] 4/5 서버 방화벽(이 서비스 포트만) · systemd"
MIN="${RELAY_PORTS%-*}"; MAX="${RELAY_PORTS#*-}"
allow() { iptables -C INPUT "$@" -j ACCEPT 2>/dev/null || iptables -I INPUT "$@" -j ACCEPT; }
allow -p tcp --dport "$SIGNAL_PORT" -m conntrack --ctstate NEW
allow -p udp --dport 3478
allow -p udp --dport "${MIN}:${MAX}"
netfilter-persistent save >/dev/null
install -m 0644 "$(dirname "$0")/notchbridge-relay.service" /etc/systemd/system/notchbridge-relay.service
systemctl daemon-reload
systemctl enable --now notchbridge-relay
systemctl restart notchbridge-relay
sleep 2
systemctl is-active --quiet notchbridge-relay || { journalctl -u notchbridge-relay -n 30 --no-pager; die "서비스가 시작되지 않았습니다"; }

echo "[relay] 5/5 완료"
print_client_settings
echo "다음: 클라우드 콘솔에서 TCP ${SIGNAL_PORT}, UDP 3478, UDP ${RELAY_PORTS} 수신을 허용했는지 확인하세요(README §2)."
