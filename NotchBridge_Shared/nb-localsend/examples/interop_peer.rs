//! 상호운용 시험용 Rust 피어(Windows Agent 엔진 역할) — Android(Kotlin) JVM 시험이 표준 입출력으로 조종한다(v0.1.3 B3).
//! 사용자 데이터·키체인을 쓰지 않는다(임시 폴더, 새 신원).
//!
//!   interop_peer <work-dir>        → "READY <port> <fingerprint>"
//! 표준 입력 줄:
//!   TRUST <fp> <host> <port> <platform>   신뢰 기록(주소 포함)          → "TRUSTED"
//!   SEND <fp> <path>                       보내기                          → "RESULT COMPLETED" | "RESULT FAILED <code>"
//!   TRUSTSEEN <platform>                   register로 찾아온 기기 모두 신뢰 → "TRUSTEDSEEN <n>"
//!   POLL                                    가져가기 확인 시작(300ms)       → "POLLING"
//!   DECIDE <accept|trust|reject>           이후 받기 승인 창에 줄 답(기본 accept) → "DECIDE <값>"
//!   SENDTEXT <fp> <본문(hex)>             텍스트 보내기(v0.1.3 B11)       → "MSGRESULT <id> <상태> <경로|오류|->"
//!   PULLMSG <fp> <host> <port>             상대의 텍스트 대기 목록 가져가기 → "PULLED <n>"
//!   WSDECK · WSGRANT <fp> · WSPOLL <fp> <host> <port>   Control Deck(v0.1.4 B1): 가짜 실행자·허용·요청 받아 가기 → "WSDECK"·"GRANTED"·"WSPOLLING", 실행 → "DECKRAN <동작>"
//!   WSDISPLAY                               화면 공유(v0.1.4 B1): 가짜 화면 → "WSDISPLAY", 받은 입력 → "DISPLAYINPUT <동작> <x> <y> <세로 휠>", 끝 → "DISPLAYEND"
//!   QUIT
//! 이벤트: 받은 텍스트 → "MESSAGE <id> <저장된 본문의 sha256> <바이트> <경로>"(본문은 찍지 않는다), 승인 창 → "INCOMING <fp> trusted=<bool> files=<n> folders=<루트:파일 수,…>", 받은 파일·폴더 루트 → "RECEIVED <path>"

use std::io::BufRead;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_localsend::identity::Identity;
use nb_localsend::service::{Decision, Device, Event, Service, ServiceConfig};
use nb_localsend::transfer::State;

struct FakeDisplay;

impl nb_localsend::display::DisplayHost for FakeDisplay {
    fn available(&self) -> bool {
        true
    }
    fn prepare(&self, request: &nb_localsend::display::DisplayRequest) -> Result<nb_localsend::display::DisplayOffer, String> {
        if request.width_pixels == 0 {
            return Err("no screen".into());
        }
        Ok(nb_localsend::display::DisplayOffer { token: None, width: 1920, height: 1080, fps: 30, codec: "h264".into(), scale: 1, extended: false })
    }
    fn run(&self, _offer: &nb_localsend::display::DisplayOffer, io: &nb_localsend::display::DisplayIo) -> String {
        use nb_localsend::display::{encode_video, DisplayEvent};
        let frame = |n: u8| encode_video(true, true, n as u64 * 1000, &[0, 0, 0, 1, 0x67, n, 0, 0, 0, 1, 0x65, n]);
        io.send(frame(1));
        let mut sent = 1u8;
        let started = std::time::Instant::now();
        while !io.stopped() && started.elapsed() < Duration::from_secs(60) {
            match io.poll() {
                Some(DisplayEvent::Keyframe) => {
                    sent += 1;
                    io.send(frame(sent));
                }
                Some(DisplayEvent::Input(i)) => say(format!("DISPLAYINPUT {} {} {} {}", i.action, i.x, i.y, i.delta_y)),
                None => std::thread::sleep(Duration::from_millis(5)),
            }
        }
        say("DISPLAYEND");
        "stopped".into()
    }
}

struct FakeDeck;

impl nb_localsend::workspace::DeckHost for FakeDeck {
    fn apps(&self) -> Vec<nb_localsend::workspace::DeckApp> {
        vec![nb_localsend::workspace::DeckApp { id: "0123456789abcdef".into(), name: "메모장".into(), running: None }]
    }
    fn keys_available(&self) -> bool {
        true
    }
    fn stats(&self) -> nb_localsend::workspace::DeckStats {
        nb_localsend::workspace::DeckStats { cpu: Some(0.25), memory_used: Some(8 << 30), memory_total: Some(16 << 30), front_app: Some("메모장".into()), ..Default::default() }
    }
    fn icon(&self, _app_id: &str) -> Option<Vec<u8>> {
        Some(vec![0x89, 0x50, 0x4E, 0x47])
    }
    fn run(&self, command: &nb_localsend::workspace::DeckCommand, _from: &str) -> nb_localsend::workspace::DeckRunResult {
        say(format!("DECKRAN {command:?}"));
        nb_localsend::workspace::DeckRunResult::ok()
    }
}

fn say(line: impl AsRef<str>) {
    use std::io::Write;
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{}", line.as_ref());
    let _ = out.flush();
}

#[tokio::main(flavor = "multi_thread", worker_threads = 4)]
async fn main() {
    let work = PathBuf::from(std::env::args().nth(1).expect("usage: interop_peer <work-dir>"));
    std::fs::create_dir_all(&work).unwrap();
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let identity = tokio::task::spawn_blocking(|| Identity::generate("NotchBridge Interop Windows")).await.unwrap().unwrap();
    let service = Service::start(
        ServiceConfig {
            alias: "Interop Windows PC".into(),
            device_model: "Windows PC".into(),
            data_dir: work.join("data"),
            receive_root: work.join("recv"),
            ports: vec![0],
            bind: "127.0.0.1".parse().unwrap(),
            discovery: false,
            approval_timeout: Duration::from_secs(30),
        },
        identity,
        tx,
    )
    .await
    .unwrap();
    service.set_require_pairing(true);
    say(format!("READY {} {}", service.port().unwrap(), service.local_fingerprint()));

    let decision = Arc::new(Mutex::new(Decision::Accept));
    let watched: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(vec![]));
    {
        let (service, decision, watched) = (service.clone(), decision.clone(), watched.clone());
        tokio::spawn(async move {
            while let Some(e) = rx.recv().await {
                match e {
                    Event::Incoming(r) => {
                        let folders: Vec<String> = r.folders.iter().map(|f| format!("{}:{}", f.name, f.files)).collect();
                        say(format!("INCOMING {} trusted={} files={} folders={}", r.sender_fingerprint, r.trusted, r.files.len(), folders.join(",")));
                        let d = *decision.lock().unwrap();
                        service.resolve_incoming(&r.id, d);
                    }
                    Event::FileReceived { path, .. } => say(format!("RECEIVED {}", path.display())),
                    Event::MessageReceived(record) => {
                        // 저장된 기록에서 다시 읽어 해시·바이트 수를 계산한다(전선의 값이 아니라 실제로 남은 값).
                        let stored = service.message(&record.id).map(|m| m.body).unwrap_or_default();
                        say(format!("MESSAGE {} {} {} {}", record.id, nb_localsend::message::sha256_hex(&stored), stored.len(), record.route.clone().unwrap_or_else(|| "-".into())));
                    }
                    Event::Updated(s) => {
                        let mut w = watched.lock().unwrap();
                        w.retain(|id| match s.transfers.iter().find(|r| &r.id == id) {
                            Some(r) if r.state == State::Completed => {
                                say("RESULT COMPLETED");
                                false
                            }
                            Some(r) if matches!(r.state, State::Failed | State::Cancelled) => {
                                say(format!("RESULT FAILED {}", r.error.clone().unwrap_or_default()));
                                false
                            }
                            _ => true,
                        });
                    }
                }
            }
        });
    }

    // 줄 단위로 바로 처리하려고 별도 스레드에서 읽어 채널로 넘긴다.
    let (ltx, mut lrx) = tokio::sync::mpsc::unbounded_channel::<String>();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            if ltx.send(line).is_err() {
                break;
            }
        }
    });
    let mut poller = None;
    while let Some(line) = lrx.recv().await {
        let parts: Vec<&str> = line.split(' ').collect();
        match parts.as_slice() {
            ["TRUST", fp, host, port, platform] => {
                let device = Device {
                    fingerprint: fp.to_string(),
                    alias: "Interop Galaxy".into(),
                    device_model: Some("SM-TEST".into()),
                    device_type: None,
                    address: host.to_string(),
                    port: port.parse().unwrap_or(53317),
                    last_seen_secs_ago: None,
                    trusted: true,
                    revoked: false,
                };
                service.trust(&device, Some(platform));
                say("TRUSTED");
            }
            ["SEND", fp, path] => match service.send(vec![PathBuf::from(path)], fp) {
                Ok(id) => watched.lock().unwrap().push(id),
                Err(e) => say(format!("RESULT FAILED {e}")),
            },
            ["SENDTEXT", fp, body] => {
                let text = hex::decode(body).ok().and_then(|b| String::from_utf8(b).ok()).unwrap_or_default();
                match service.send_message(text, None, fp) {
                    Ok(id) => {
                        let service = service.clone();
                        tokio::spawn(async move {
                            use nb_localsend::message::MessageState;
                            for _ in 0..600 {
                                if let Some(m) = service.message(&id).filter(|m| !matches!(m.state, MessageState::Connecting | MessageState::Sending)) {
                                    let state = serde_json::to_value(m.state).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default();
                                    say(format!("MSGRESULT {id} {state} {}", m.route.or(m.error).unwrap_or_else(|| "-".into())));
                                    return;
                                }
                                tokio::time::sleep(Duration::from_millis(50)).await;
                            }
                            say(format!("MSGRESULT {id} TIMEOUT -"));
                        });
                    }
                    Err(e) => say(format!("MSGRESULT - REFUSED {e}")),
                }
            }
            ["PULLMSG", fp, host, port] => {
                let n = service.pull_messages(host, port.parse().unwrap_or(53317), fp, "local", Duration::from_secs(15)).await;
                say(format!("PULLED {}", n.map(|n| n.to_string()).unwrap_or_else(|e| format!("ERROR {e}"))));
            }
            ["WSDECK"] => {
                // Control Deck(v0.1.4 B1): 가짜 실행자 — 실행한 동작을 줄로 알린다(실제로 아무것도 실행하지 않는다).
                service.workspace().set_deck_host(Some(Arc::new(FakeDeck)));
                say("WSDECK");
            }
            ["WSDISPLAY"] => {
                // 화면 공유(v0.1.4 B1): 가짜 화면 — 정해진 영상 바이트를 보내고, 받은 입력을 줄로 알린다.
                service.displays().set_host(Some(Arc::new(FakeDisplay)));
                say("WSDISPLAY");
            }
            ["WSGRANT", fp] => {
                service.set_workspace_access(fp, true);
                say("GRANTED");
            }
            ["USBLINK", host, port] => {
                // USB 직접 연결(v0.1.4 B1): TCP 소켓을 "케이블"로 삼아 호스트(PC) 쪽 다중화기를 올린다 → "USBUP <건너편 지문> <문 포트>".
                struct Cable(std::net::TcpStream);
                impl nb_localsend::usblink::Channel for Cable {
                    fn read(&self, buf: &mut [u8]) -> std::io::Result<usize> {
                        std::io::Read::read(&mut &self.0, buf)
                    }
                    fn write_all(&self, data: &[u8]) -> std::io::Result<()> {
                        std::io::Write::write_all(&mut &self.0, data)
                    }
                    fn close(&self) {
                        let _ = self.0.shutdown(std::net::Shutdown::Both);
                    }
                }
                let cable = std::net::TcpStream::connect((*host, port.parse::<u16>().unwrap_or(0))).expect("cable");
                let service = service.clone();
                std::thread::spawn(move || {
                    let hello = || nb_localsend::usblink::Hello { version: 1, fingerprint: service.local_fingerprint(), alias: service.local_alias(), platform: "windows".into(), server_port: service.port().unwrap_or(0), services: None };
                    let up = |peer: &nb_localsend::usblink::Hello, door: u16| {
                        service.set_usb_door(&peer.fingerprint, Some(door));
                        say(format!("USBUP {} {door}", peer.fingerprint));
                    };
                    let down = |peer: &nb_localsend::usblink::Hello| {
                        service.set_usb_door(&peer.fingerprint, None);
                        say("USBDOWN");
                    };
                    let stop = std::sync::atomic::AtomicBool::new(false);
                    let end = nb_localsend::usblink::run_link(std::sync::Arc::new(Cable(cable)), true, &hello, &|| service.port().unwrap_or(0), &up, &down, &stop);
                    say(format!("USBEND {end}"));
                });
            }
            ["WSPOLLUSB", fp] => {
                // 그 기기로 가는 첫 번째 주소(케이블의 문)로만 요청을 받아 간다 → 고른 길을 "WSUSBROUTE <경로> <주소>"로 알린다.
                let (service, fp) = (service.clone(), fp.to_string());
                tokio::spawn(async move {
                    let mut told = false;
                    loop {
                        let Some(ep) = service.endpoints_for(&fp).into_iter().next() else { break };
                        if !told {
                            // 요청은 태블릿이 쥐고 기다린다(긴 대기) — 고른 길은 묻기 전에 알린다.
                            told = true;
                            say(format!("WSUSBROUTE {} {}", ep.route, ep.host));
                        }
                        if service.workspace_poll_once(&ep.host, ep.port, &fp).await.is_err() {
                            tokio::time::sleep(Duration::from_millis(200)).await;
                        }
                    }
                });
                say("WSPOLLING");
            }
            ["WSPOLL", fp, host, port] => {
                // 태블릿의 요청을 받아 간다(나가는 연결만) — 닿는 동안 이어서 묻는다.
                let (service, fp, host, port) = (service.clone(), fp.to_string(), host.to_string(), port.parse().unwrap_or(53317));
                tokio::spawn(async move {
                    loop {
                        if service.workspace_poll_once(&host, port, &fp).await.is_err() {
                            tokio::time::sleep(Duration::from_millis(200)).await;
                        }
                    }
                });
                say("WSPOLLING");
            }
            ["TRUSTSEEN", platform] => {
                // register로 이 피어를 찾아온 기기(에뮬레이터 등)를 모두 신뢰한다 — 시험 전용.
                let seen = service.snapshot().devices;
                for d in &seen {
                    service.trust(d, Some(platform));
                }
                say(format!("TRUSTEDSEEN {}", seen.len()));
            }
            ["POLL"] => {
                poller.get_or_insert_with(|| service.spawn_pull_poller(Duration::from_millis(300)));
                say("POLLING");
            }
            ["DECIDE", d] => {
                *decision.lock().unwrap() = match *d {
                    "trust" => Decision::TrustAndAccept,
                    "reject" => Decision::Reject,
                    _ => Decision::Accept,
                };
                say(format!("DECIDE {d}"));
            }
            ["QUIT"] => break,
            _ => say(format!("UNKNOWN {line}")),
        }
    }
    service.stop();
}
