# notchbridge-relay 무료 서버 배포 키트

> 상태: **배포하지 않았다.** 서버 계정·공인 IP는 사용자 것이어야 하고, 외부 서비스에 배포할지는 사용자가 정한다. 이 키트는 사용자가 직접 실행하는 절차와 스크립트다.
>
> 검증 범위:
> - 이 Mac에서 확인했다: 키트와 같은 openssl 명령으로 만든 인증서·고정값으로 wss 접속을 시험했다(`nb-remote/tests/tls_pin.rs`). `make-source.sh` 묶음만으로 relay가 `--locked` 빌드되는 것도 확인했다.
> - 확인하지 못했다: 실제 Ubuntu/Oracle VM에서 `setup-relay.sh`를 실행하는 것(**UNVERIFIED**).

## 1. 무료로 운영할 수 있나 — 조사 결과(2026-11-12 기준)

결론: **Oracle Cloud Always Free로 0원 운영은 가능하다. 다만 계속 무료로 유지된다는 보장은 없다.** 아래 조건은 Oracle 공식 문서([Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm))에서 확인했다.

| 항목 | 공식 문서 내용 | 이 서버에 주는 의미 |
|---|---|---|
| AMD VM.Standard.E2.1.Micro | 최대 2대, 1/8 OCPU, 메모리 1GB, 인터넷 대역폭 최대 50Mbps | 운영에는 충분하다. 빌드는 느리다(스왑 필요 — 스크립트가 만든다) |
| Ampere A1(Arm) | 월 1,500 OCPU-시간·9,000 GB-시간(= 2 OCPU·12GB). 2026년에 절반으로 줄었다는 보도가 있다([InfoQ](https://www.infoq.com/news/2026/07/oracle-cloud-free-tier-limits/)) | 빌드가 빠르다. 지역에 따라 용량 부족으로 만들 수 없을 때가 있다 |
| 나가는 데이터 | 월 10TB | TURN 중계를 1GB 하면 서버 송수신이 약 2GB다. 개인 사용은 한도 안이다 |
| 블록 볼륨 | 합계 200GB(부트 볼륨 포함) | 충분하다 |
| 지역 | Always Free 자원은 **홈 지역**에서만 만들 수 있다 | 계정을 만들 때 고른 지역이다(예: 서울·춘천). 나중에 바꿀 수 없다 |
| **유휴 회수** | 7일 동안 CPU 95번째 백분위가 20% 미만이고 네트워크 사용률이 20% 미만이면(A1은 메모리 20% 미만도 조건) "유휴"로 보고 Oracle이 회수할 수 있다 | **개인용 중계 서버는 거의 항상 이 조건에 해당한다. 회수될 위험이 높다.** 문서에 유료 전환(PAYG) 계정의 예외는 적혀 있지 않다 |

**대응**
- 인위적으로 부하를 만들어 회수를 피하는 방법은 쓰지 않는다. 제공자 정책을 우회하는 일이다.
- 서버는 상태를 저장하지 않는다. 회수되면 같은 스크립트로 다시 세운다.
- `/etc/notchbridge-relay` 백업(§6)을 되돌리면 인증서 고정값과 접근 키가 그대로라, 클라이언트는 **서버 주소(IP)만** 바꾸면 된다.

**다른 무료 후보**

| 후보 | 판단 |
|---|---|
| Google Cloud e2-micro(Always Free) | 무료 나가는 데이터가 월 1GB 수준이다(제3자 자료 기준, 공식 페이지 미확인). 중계(TURN)를 쓰면 금방 넘어 유료가 된다. Signaling 전용(`--turn` 없이, P2P만, 중계 없음)이라면 0원일 가능성이 있다 |
| 집 PC·NAS 직접 운영 | 포트포워딩이 필요하다. 지시서 금지 사항이라 쓰지 않는다 |
| 소형 VPS(월 4~6달러) | 유료다. 사용자 결정("무료만 고려")에 따라 제외한다 |

## 2. Oracle Cloud 준비(사용자가 콘솔에서)

1. Oracle Cloud 계정을 만든다. 카드 확인이 필요하고, **홈 지역**을 고른다.
2. Compute › Instances › Create로 인스턴스를 만든다.

   | 항목 | 값 |
   |---|---|
   | 이미지 | Canonical **Ubuntu 24.04**(또는 22.04) |
   | Shape | `VM.Standard.E2.1.Micro`(Always Free) 또는 `VM.Standard.A1.Flex` 1~2 OCPU |
   | 네트워크 | 공인 IPv4 주소 할당 |
   | SSH | 내 공개 키를 넣는다(비밀번호 로그인 없음) |

3. 인스턴스의 VCN › Security List(또는 NSG)에 **수신 규칙**을 추가한다. 출발지는 `0.0.0.0/0`이다.

   | 프로토콜 | 포트 | 용도 |
   |---|---|---|
   | TCP | 8443 | Signaling(wss) |
   | UDP | 3478 | STUN/TURN |
   | UDP | 49160-49200 | TURN 중계 |

   - SSH(TCP 22)는 기본 규칙에 이미 있다.
   - 이 포트들은 공개되지만 보호돼 있다.
     - Signaling은 **접근 키**가 없으면 쓸 수 없다.
     - TURN은 Signaling이 발급하는 12시간짜리 HMAC 자격이 없으면 쓸 수 없다.
     - 서버는 파일 내용을 볼 수 없다(E2EE).
4. 인스턴스의 **공인 IP**를 적어 둔다.

## 3. 소스 올리기(이 Mac에서)

```
bash NotchBridge_Relay/deploy/make-source.sh ~/relay-source.tar.gz        # 커밋된 HEAD 기준
scp ~/relay-source.tar.gz ubuntu@<공인 IP>:~/
scp -r NotchBridge_Relay/deploy ubuntu@<공인 IP>:~/deploy
```

묶음에는 Rust 작업 공간 소스만 들어간다. 앱·dist·서명키·비밀은 넣지 않는다.

## 4. 설치(서버에서)

```
ssh ubuntu@<공인 IP>
sudo bash ~/deploy/setup-relay.sh --public-ip <공인 IP> --source ~/relay-source.tar.gz
```

스크립트가 하는 일:
1. 빌드 도구를 설치한다. 메모리가 적으면 2GB 스왑을 만든다.
2. 빌드 전용 사용자 `nbbuild`의 홈에 Rust를 받아 relay를 빌드한다.
   - 처음에는 오래 걸린다. Micro 인스턴스는 수십 분 이상 걸릴 수 있다.
3. 비밀과 인증서를 만든다(`/etc/notchbridge-relay`).
   - TURN 비밀과 접근 키는 무작위로 만든다. 이미 있으면 그대로 둔다.
   - 자체 서명 인증서(10년, EC P-256)를 만든다. 이미 있으면 그대로 둔다.
4. 서버 OS 방화벽(iptables)에 위 포트만 허용하고 저장한다. 이어서 systemd 서비스 `notchbridge-relay`를 시작한다.
   - 서비스는 권한이 없는 사용자 `nbrelay`로 돌고, systemd 격리 옵션을 쓴다.
5. 클라이언트에 넣을 값을 출력한다.

   ```
   원격 서버 주소       : wss://<공인 IP>:8443/v1/signal
   서버 인증서 SHA-256  : <64자리 hex>
   접근 키              : sudo cat /etc/notchbridge-relay/access-key.txt
   ```

나중에 같은 값을 다시 보려면 `sudo bash ~/deploy/setup-relay.sh --status`를 실행한다.

## 5. 클라이언트 설정

- **Mac(NotchManager):** 파일 트레이 › 기기 › 다른 네트워크(원격)에서 서버 주소, 자체 서명 인증서 SHA-256, 접근 키를 넣고 저장한다. "서버 연결됨"이 보이면 된다.
- **Windows(NotchBridge):** 창 › 설정에서 원격 서버 주소, 서버 인증서 SHA-256, 서버 접근 키를 넣고 저장한 뒤 **지금 다시 시작**을 누른다. 자가 진단의 "원격 서버" 항목이 PASS여야 한다.
- 그다음 Mac에서 **등록 코드 만들기**를 누르고 Windows에 입력해 등록한다(`docs/notchbridge/WINDOWS_AGENT_SETUP.md` §4).
- 접근 키는 화면 공유·채팅·저장소에 붙이지 않는다. Mac은 키체인에, Windows는 DPAPI로 보관한다.

## 6. 운영

| 할 일 | 방법 |
|---|---|
| 로그 | `journalctl -u notchbridge-relay -f`. 개수·상태만 남고 내용·이름·지문은 남지 않는다 |
| 백업 | `sudo tar czf ~/nb-relay-backup.tgz -C / etc/notchbridge-relay` → `scp`로 내려받는다. 비밀이 들어 있으니 안전한 곳에만 둔다 |
| 회수·재설치 후 | 새 인스턴스에 백업을 `/etc/notchbridge-relay`로 풀고 §4를 실행한다. 클라이언트는 서버 주소만 새 IP로 바꾼다 |
| 데이터 사용량 | Oracle 콘솔 › Billing › Cost Analysis |
| 업데이트 | 새 묶음을 올리고 §4를 다시 실행한다. 비밀·인증서는 유지된다 |
| 끄기·지우기 | `sudo systemctl disable --now notchbridge-relay`, 그다음 콘솔에서 인스턴스를 종료한다 |

## 7. 이 키트가 하지 않는 일

- 클라우드 계정 생성, 콘솔 보안 규칙 변경, 원격 실행. 모두 사용자가 직접 한다.
- 도메인·공인 인증서(Let's Encrypt). 자체 서명 인증서와 클라이언트 고정값으로 대신한다.
  - 도메인이 생기면 `--tls-cert`/`--tls-key`를 공인 인증서로 바꾸고, 클라이언트의 고정값을 비운다.
- UDP가 막힌 망을 위한 TURN-TCP/TLS(443). 우회 성격이 있어 기본으로 넣지 않는다(`NETWORK_CONNECTIVITY.md` §5).
