//! notchbridge-remote — NotchManager.app 안의 원격 연결 helper.
//!
//! Swift(NotchBridgeRemoteController)가 이 프로세스를 띄우고 stdin/stdout에 JSON 한 줄씩 주고받는다.
//! - stdin이 닫히면(앱 종료·비정상 종료) 바로 끝난다 — 고아 프로세스가 남지 않는다.
//! - 로그는 stderr로만, 비밀값(페어링 키·접근 키)은 로그에 쓰지 않는다.
//! - 페어링 키는 `paired` 이벤트로 Swift에 넘겨 키체인에 저장하고, 시작할 때 `peers` 명령으로 다시 받는다(디스크에 쓰지 않음).

use std::io::Write;
use std::net::SocketAddr;
use std::time::Duration;

use nb_remote::agent::{self, AgentConfig, AgentEvent, Command};
use nb_remote::crypto::PairKey;
use nb_remote::enroll::{HostEvent, HostProvision};
use nb_remote::provision::EnrollSecret;
use nb_remote::pairing::PairIdentity;
use nb_remote::peer::PeerSpec;
use nb_remote::signal::ServerConfig;
use serde::Deserialize;
use serde_json::json;
use tokio::io::{AsyncBufReadExt, BufReader};

#[derive(Deserialize)]
struct ServerArg {
    url: String,
    #[serde(default)]
    access_key: Option<String>,
    #[serde(default)]
    cert_sha256: Option<String>,
}

#[derive(Deserialize)]
struct PeerArg {
    fingerprint: String,
    alias: String,
    key: String,
}

/// 사전 설정 한 건(비밀 포함 — 로그·오류 메시지에 쓰지 않는다).
#[derive(Deserialize)]
struct ProvisionArg {
    id: String,
    secret: String,
    expires_at: u64,
    #[serde(default)]
    used_by: Option<String>,
    #[serde(default)]
    rejected: bool,
}

#[derive(Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
enum Input {
    Start {
        server: Option<ServerArg>,
        identity: PairIdentity,
        local_port: u16,
        #[serde(default)]
        force_relay: bool,
    },
    Peers { peers: Vec<PeerArg> },
    PairStart,
    PairJoin { code: String },
    PairDecide { accept: bool },
    PairCancel,
    Revoke { fingerprint: String },
    /// 대기 중인 사전 설정 목록(Swift가 키체인에서 읽어 넘긴다).
    Provisions { list: Vec<ProvisionArg> },
    /// LAN 등록 프레임(Swift BridgeServer가 받은 것 + TLS 클라이언트 지문).
    EnrollFrames { session: String, id: String, peer_fp: String, frames: Vec<String> },
    EnrollDecide { id: String, accept: bool },
    Shutdown,
}

fn emit(value: serde_json::Value) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{value}");
    let _ = out.flush();
}

fn event_json(event: &AgentEvent) -> serde_json::Value {
    match event {
        AgentEvent::Signal { state, detail, turn } => json!({"event": "signal", "state": state, "detail": detail, "turn": turn}),
        AgentEvent::Peer(s) => json!({
            "event": "peer", "fingerprint": s.fingerprint, "online": s.online, "link": s.link,
            "route": s.route, "tunnel_port": s.tunnel_port, "detail": s.detail
        }),
        AgentEvent::PairCode { code, expires_in } => json!({"event": "pair_code", "code": code, "expires_in": expires_in}),
        AgentEvent::PairVerify { peer, sas } => json!({"event": "pair_verify", "peer": peer, "sas": sas}),
        AgentEvent::Paired { peer, key } => json!({"event": "paired", "peer": peer, "key": key.to_base64()}),
        AgentEvent::PairFailed(reason) => json!({"event": "pair_failed", "reason": reason}),
        AgentEvent::RevokedByPeer(fp) => json!({"event": "revoked_by_peer", "fingerprint": fp}),
        AgentEvent::Enroll(e) => match e {
            HostEvent::Frames { session, frames } => json!({"event": "enroll_frames", "session": session, "frames": frames}),
            HostEvent::Verify { id, session, peer, sas, transport } => {
                json!({"event": "enroll_verify", "id": id, "session": session, "peer": peer, "sas": sas, "transport": transport.as_str()})
            }
            HostEvent::Enrolled { id, session, peer, key, renewal } => json!({
                "event": "enrolled", "id": id, "session": session, "peer": peer, "key": key.to_base64(), "renewal": renewal
            }),
            HostEvent::Failed { id, session, reason } => json!({"event": "enroll_failed", "id": id, "session": session, "reason": reason}),
        },
        // Mac helper는 Windows 쪽 등록 클라이언트를 쓰지 않는다.
        AgentEvent::EnrollClient(_) => json!({"event": "error", "message": "unexpected enroll client event"}),
    }
}

#[tokio::main]
async fn main() {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("warn")).target(env_logger::Target::Stderr).init();
    emit(json!({"event": "ready", "version": env!("CARGO_PKG_VERSION"), "protocol": 1}));
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    let mut agent: Option<agent::Agent> = None;
    let mut events: Option<tokio::sync::mpsc::UnboundedReceiver<AgentEvent>> = None;
    loop {
        tokio::select! {
            line = lines.next_line() => {
                let Ok(Some(line)) = line else { break }; // stdin 닫힘 → 종료
                if line.trim().is_empty() { continue }
                let input = match serde_json::from_str::<Input>(&line) {
                    Ok(i) => i,
                    Err(e) => { emit(json!({"event": "error", "message": format!("bad command: {e}")})); continue }
                };
                match input {
                    Input::Start { server, identity, local_port, force_relay } => {
                        if agent.is_some() { emit(json!({"event": "error", "message": "already started"})); continue }
                        let config = AgentConfig {
                            server: server.map(|s| ServerConfig { url: s.url, access_key: s.access_key, cert_sha256: s.cert_sha256 }),
                            identity,
                            local_service: SocketAddr::from(([127, 0, 0, 1], local_port)),
                            force_relay,
                            idle_timeout: Duration::from_secs(300),
                            client_name: format!("notchmanager-mac/{}", env!("CARGO_PKG_VERSION")),
                        };
                        let (a, rx) = agent::spawn(config);
                        agent = Some(a);
                        events = Some(rx);
                    }
                    Input::Shutdown => break,
                    other => {
                        let Some(a) = &agent else { emit(json!({"event": "error", "message": "not started"})); continue };
                        match other {
                            Input::Peers { peers } => {
                                let mut specs = vec![];
                                for p in peers {
                                    match PairKey::from_base64(&p.key) {
                                        Ok(key) => specs.push(PeerSpec { fingerprint: p.fingerprint, alias: p.alias, key }),
                                        Err(_) => emit(json!({"event": "error", "message": "invalid peer key", "fingerprint": p.fingerprint})),
                                    }
                                }
                                a.send(Command::SetPeers(specs));
                            }
                            Input::PairStart => a.send(Command::PairStart),
                            Input::PairJoin { code } => a.send(Command::PairJoin(code)),
                            Input::PairDecide { accept } => a.send(Command::PairDecide(accept)),
                            Input::PairCancel => a.send(Command::PairCancel),
                            Input::Revoke { fingerprint } => a.send(Command::Revoke(fingerprint)),
                            Input::Provisions { list } => {
                                let mut out = vec![];
                                for p in list {
                                    match EnrollSecret::from_base64(&p.secret) {
                                        Ok(secret) => out.push(HostProvision {
                                            id: p.id, secret, expires_at: p.expires_at, used_by: p.used_by, rejected: p.rejected,
                                        }),
                                        Err(_) => emit(json!({"event": "error", "message": "invalid provisioning secret", "id": p.id})),
                                    }
                                }
                                a.send(Command::SetProvisions(out));
                            }
                            Input::EnrollFrames { session, id, peer_fp, frames } => {
                                a.send(Command::EnrollFrames { session, id, tls_fp: peer_fp, frames })
                            }
                            Input::EnrollDecide { id, accept } => a.send(Command::EnrollDecide { id, accept }),
                            Input::Start { .. } | Input::Shutdown => {}
                        }
                    }
                }
            }
            Some(event) = recv(&mut events) => emit(event_json(&event)),
        }
    }
    if let Some(a) = agent {
        a.send(Command::Shutdown);
        tokio::time::sleep(Duration::from_millis(200)).await; // 폐기 통지 등 마지막 송신 여유
    }
}

async fn recv(rx: &mut Option<tokio::sync::mpsc::UnboundedReceiver<AgentEvent>>) -> Option<AgentEvent> {
    match rx {
        Some(rx) => rx.recv().await,
        None => std::future::pending().await,
    }
}
