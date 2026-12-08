//! 자가 진단(`NotchBridge.exe --selftest`, `notchbridge-cli selftest`) — 사용자 PC에서의 첫 실행 확인용.
//! 결과를 로그와 화면에 PASS/FAIL로 남긴다. 비밀은 출력하지 않는다(지문 앞 8자만).

use std::net::{Ipv4Addr, SocketAddrV4, TcpListener, UdpSocket};
use std::time::Duration;

use crate::platform;
use crate::store::Store;

#[derive(Debug, Clone)]
pub struct Check {
    pub name: &'static str,
    pub ok: bool,
    pub detail: String,
}

pub struct Report {
    pub checks: Vec<Check>,
}

impl Report {
    pub fn passed(&self) -> bool {
        self.checks.iter().all(|c| c.ok)
    }

    pub fn text(&self) -> String {
        let mut out = format!(
            "NotchBridge for Windows {} 자가 진단 — {}\n",
            crate::version_label(),
            if self.passed() { "모두 통과" } else { "실패 항목 있음" }
        );
        for c in &self.checks {
            out.push_str(&format!("[{}] {} — {}\n", if c.ok { "PASS" } else { "FAIL" }, c.name, c.detail));
        }
        out
    }
}

fn check(name: &'static str, result: Result<String, String>) -> Check {
    match result {
        Ok(detail) => Check { name, ok: true, detail },
        Err(detail) => Check { name, ok: false, detail },
    }
}

fn writable(dir: &std::path::Path) -> Result<String, String> {
    std::fs::create_dir_all(dir).map_err(|e| format!("{} — {e}", dir.display()))?;
    let probe = dir.join(".notchbridge-selftest");
    std::fs::write(&probe, b"ok").map_err(|e| format!("{} — {e}", dir.display()))?;
    let _ = std::fs::remove_file(&probe);
    Ok(dir.display().to_string())
}

/// `extra`: 호출한 쪽만 할 수 있는 검사(창 표시 — 실행 파일 쪽에서 창 프로세스를 띄워 본다).
pub async fn run(store: &Store, agent_running: bool, extra: Vec<Check>) -> Report {
    let mut checks = vec![check("데이터 폴더(Known Folder LocalAppData)", writable(store.dir()))];
    let settings = store.settings();
    let receive = settings.receive_dir.clone().unwrap_or_else(platform::default_receive_dir);
    checks.push(check("받는 폴더(Known Folder Downloads)", writable(&receive)));
    checks.push(check("비밀 보호(DPAPI)", {
        let sample = b"notchbridge-selftest";
        match platform::protect(sample).and_then(|sealed| platform::unprotect(&sealed)) {
            Ok(plain) if plain == sample => Ok(if cfg!(windows) { "보호·복원 일치".into() } else { "개발 빌드: 보호 없음(0600 파일)".into() }),
            Ok(_) => Err("복원 값 불일치".into()),
            Err(e) => Err(e.to_string()),
        }
    }));
    checks.push(Check {
        name: "기기 신원",
        ok: true,
        detail: store.existing_fingerprint().map(|fp| format!("지문 {}", nb_localsend::identity::short_code(&fp))).unwrap_or_else(|| "아직 없음(처음 실행 때 만듦)".into()),
    });
    checks.push(Check { name: "자동 시작(HKCU Run)", ok: true, detail: if platform::autostart_enabled() { "켜짐".into() } else { "꺼짐".into() } });
    checks.push(check(
        "LAN 수신 포트(53317~53327)",
        if agent_running {
            Ok("Agent 실행 중 — Agent가 쓰고 있음".into())
        } else {
            (53317..=53327u16)
                .find(|p| TcpListener::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, *p)).is_ok())
                .map(|p| format!("{p} 사용 가능"))
                .ok_or_else(|| "모두 사용 중 — 다른 LocalSend 앱을 확인하세요".into())
        },
    ));
    checks.push(check(
        "LAN 탐색(UDP 멀티캐스트 224.0.0.167)",
        UdpSocket::bind("0.0.0.0:0")
            .and_then(|s| s.join_multicast_v4(&Ipv4Addr::new(224, 0, 0, 167), &Ipv4Addr::UNSPECIFIED))
            .map(|_| "가입 가능".into())
            .map_err(|e| format!("가입 실패 — {e}(망·정책 확인)")),
    ));
    checks.push(cable_check(store).await);
    checks.push(match (&settings.server_url, settings.remote_enabled) {
        (Some(url), true) => {
            let result = match nb_remote::signal::validate_url(url) {
                Ok((_, host, port)) => match tokio::time::timeout(Duration::from_secs(8), tokio::net::TcpStream::connect((host.as_str(), port))).await {
                    Ok(Ok(_)) => Ok(format!("{url} TCP 연결 가능")),
                    Ok(Err(e)) => Err(format!("연결 실패 — {e}")),
                    Err(_) => Err("연결 시간 초과(방화벽·프록시·서버 확인 — 정책 차단이면 우회하지 마세요)".into()),
                },
                Err(e) => Err(e.to_string()),
            };
            check("원격 서버(Signaling)", result)
        }
        _ => Check { name: "원격 서버(Signaling)", ok: true, detail: "미설정 — 같은 네트워크(LAN)만".into() },
    });
    // 개인용 설치: 지정된 Mac과 등록 상태(비밀 없음). 지정 Mac 연결 확인은 고정 지문 `GET /info`로만 판정한다.
    if let Some(t) = &settings.target {
        let pending = store.pending_enrollment().is_some();
        checks.push(Check {
            name: "지정된 Mac(개인용 설치)",
            ok: true,
            detail: format!("{} · 지문 {} · {}", t.alias, nb_localsend::identity::short_code(&t.fingerprint),
                            if pending { "등록 대기(Mac 승인 필요)" } else { "등록 완료" }),
        });
    }
    if let Some(other) = &settings.provisioning_conflict {
        checks.push(Check { name: "사전 설정", ok: false, detail: format!("다른 Mac({other})용 설치 파일 — 적용하지 않음") });
    }
    checks.extend(extra);
    let report = Report { checks };
    log::info!("selftest\n{}", report.text());
    report
}

const CABLE: &str = "케이블 링크(Thunderbolt·USB4)";

/// 콘솔 창 없이 명령을 돌려 출력(표준 출력+오류)을 돌려준다 — 자가 진단 전용. Windows가 아니면 빈 문자열.
fn quiet(program: &str, args: &[&str]) -> String {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        match std::process::Command::new(program).args(args).creation_flags(CREATE_NO_WINDOW).output() {
            Ok(o) => format!("{}{}", String::from_utf8_lossy(&o.stdout), String::from_utf8_lossy(&o.stderr)),
            Err(e) => format!("({program} 실행 실패: {e})"),
        }
    }
    #[cfg(not(windows))]
    {
        let _ = (program, args);
        String::new()
    }
}

/// 케이블 링크(v0.1.3 B12): Thunderbolt·USB4 어댑터 · 주소 · 네트워크 종류 · 탐색 그룹 가입 · 이웃 · Mac으로 나가는 연결.
/// 케이블이 없으면 실패가 아니다(안내만). 링크가 있는데 Mac에 닿지 못하면 실패. 원문은 `usb-check.txt`에 남긴다.
async fn cable_check(store: &Store) -> Check {
    let links: Vec<platform::Adapter> = platform::adapters().into_iter().filter(|a| a.transport() == "usb").collect();
    if links.is_empty() {
        if !platform::galaxy_usb_attached() {
            return Check { name: CABLE, ok: true, detail: "케이블 링크 없음 — Thunderbolt/USB4 케이블로 Mac과 연결하면 어댑터가 생깁니다".into() };
        }
        // Galaxy가 꽂혀 있는데 케이블 네트워크가 없다: 어댑터 전부와, 게이트웨이(테더링이면 Galaxy)로 나가는 연결을 적는다.
        let mut lines = vec!["Galaxy가 USB로 꽂혀 있지만 케이블 네트워크(USB 테더링) 어댑터가 없습니다. 어댑터 목록:".to_string()];
        lines.extend(platform::adapter_summary().into_iter().map(|l| format!("  {l}")));
        lines.push("Galaxy의 USB 장치(ID · 이름 · 종류 · 드라이버 · 상태):".into());
        lines.extend(platform::galaxy_usb_summary().into_iter().map(|l| format!("  {l}")));
        for ip in platform::default_gateways() {
            let result = match tokio::time::timeout(Duration::from_secs(3), tokio::net::TcpStream::connect((ip, nb_localsend::dto::DEFAULT_PORT))).await {
                Ok(Ok(_)) => "연결됨".to_string(),
                Ok(Err(e)) => format!("실패 — {e}"),
                Err(_) => "시간 초과".to_string(),
            };
            lines.push(format!("  → {ip}:{} {result}", nb_localsend::dto::DEFAULT_PORT));
        }
        let _ = std::fs::write(store.dir().join("usb-check.txt"), lines.join("\n"));
        return Check { name: CABLE, ok: false, detail: format!("\n{}", lines.join("\n")) };
    }
    let mut lines: Vec<String> = vec![];
    let mut raw = String::new();
    let mut targets: Vec<(std::net::Ipv4Addr, u16)> = vec![];
    let mut up_with_address = false;
    for a in &links {
        let addresses = a.ipv4.iter().map(|(ip, p)| format!("{ip}/{p}")).collect::<Vec<_>>().join(", ");
        lines.push(format!("{} ({}) #{} · {} · {}", a.description, a.friendly_name, a.index, if a.up { "연결됨" } else { "끊김" }, if addresses.is_empty() { "IPv4 없음".to_string() } else { addresses }));
        if !a.up {
            continue;
        }
        up_with_address |= !a.ipv4.is_empty();
        let category = quiet("powershell", &["-NoProfile", "-Command", &format!("(Get-NetConnectionProfile -InterfaceIndex {}).NetworkCategory", a.index)]);
        lines.push(format!("  네트워크 종류: {}", if category.trim().is_empty() { "확인 못 함" } else { category.trim() }));
        let joins = quiet("netsh", &["interface", "ipv4", "show", "joins", &format!("interface={}", a.index)]);
        lines.push(format!("  탐색 그룹(224.0.0.167) 가입: {}", if joins.contains("224.0.0.167") { "예" } else { "아니오(NotchBridge Agent가 실행 중인지 확인)" }));
        raw.push_str(&format!("== netsh joins #{} ==\n{joins}\n", a.index));
        let near = platform::neighbors(a.index);
        lines.push(format!("  이웃: {}", if near.is_empty() { "없음".to_string() } else { near.iter().map(|ip| ip.to_string()).collect::<Vec<_>>().join(", ") }));
        targets.extend(near.into_iter().map(|ip| (ip, nb_localsend::dto::DEFAULT_PORT)));
    }
    // 신뢰한 기기가 케이블 쪽 주소로 보였던 적이 있으면 그 주소도 시험한다.
    let trust = nb_localsend::trust::TrustStore::open(store.dir().join("trusted-devices.json"));
    for t in trust.all().into_iter().filter(|t| t.is_trusted()) {
        if let (Some(a), Some(p)) = (t.last_address.as_deref().and_then(|a| a.parse::<std::net::Ipv4Addr>().ok()), t.last_port)
            && platform::route_for(&a.to_string()) == "usb" && !targets.contains(&(a, p)) {
                targets.push((a, p));
            }
    }
    let mut reached = false;
    for (ip, port) in &targets {
        let result = match tokio::time::timeout(Duration::from_secs(3), tokio::net::TcpStream::connect((*ip, *port))).await {
            Ok(Ok(_)) => {
                reached = true;
                "연결됨".to_string()
            }
            Ok(Err(e)) => format!("실패 — {e}"),
            Err(_) => "시간 초과".to_string(),
        };
        lines.push(format!("  → {ip}:{port} {result}"));
    }
    if up_with_address && targets.is_empty() {
        lines.push("  Mac 주소를 아직 모릅니다(이웃 없음) — Mac의 NotchManager가 켜져 있는지 확인".into());
    }
    raw.push_str(&format!("== Get-NetConnectionProfile ==\n{}\n", quiet("powershell", &["-NoProfile", "-Command", "Get-NetConnectionProfile | Format-List"])));
    let _ = std::fs::write(store.dir().join("usb-check.txt"), format!("{}\n\n{raw}", lines.join("\n")));
    Check { name: CABLE, ok: !up_with_address || reached, detail: format!("\n{}", lines.join("\n")) }
}

