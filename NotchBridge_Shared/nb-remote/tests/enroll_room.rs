//! 원격 등록 room — 자체 Relay + Mac 역할 agent(사전 설정 대기) ↔ Windows 역할 agent(등록 room 참가). 127.0.0.1.

use std::net::SocketAddr;
use std::time::Duration;

use nb_remote::agent::{self, AgentConfig, AgentEvent, Command};
use nb_remote::enroll::{ClientStatus, HostEvent, HostProvision};
use nb_remote::pairing::PairIdentity;
use nb_remote::provision::{Provisioning, Remote, Target};
use nb_remote::signal::ServerConfig;
use tokio::sync::mpsc::UnboundedReceiver;

const WAIT: Duration = Duration::from_secs(30);
const MAC_FP: &str = "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789";
const WIN_FP: &str = "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF";

fn config(url: &str, fp: &str, platform: &str) -> AgentConfig {
    AgentConfig {
        server: Some(ServerConfig { url: url.into(), access_key: None, cert_sha256: None }),
        identity: PairIdentity { alias: platform.into(), model: platform.into(), platform: platform.into(), fingerprint: fp.into() },
        local_service: SocketAddr::from(([127, 0, 0, 1], 9)),
        force_relay: false,
        idle_timeout: Duration::from_secs(60),
        client_name: format!("test-{platform}"),
    }
}

async fn until<T>(rx: &mut UnboundedReceiver<AgentEvent>, who: &str, mut f: impl FnMut(&AgentEvent) -> Option<T>) -> T {
    tokio::time::timeout(WAIT, async {
        loop {
            let e = rx.recv().await.expect("agent alive");
            if std::env::var_os("NB_TRACE").is_some() {
                eprintln!("[{who}] {e:?}");
            }
            if let Some(t) = f(&e) {
                return t;
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("{who}: timeout"))
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn enrollment_over_relay_room() {
    let _ = env_logger::builder().is_test(true).try_init();
    let relay = notchbridge_relay::start(notchbridge_relay::RelayConfig::default()).await.unwrap();
    let url = format!("ws://{}", relay.signal_addr);
    let target = Target { device_id: MAC_FP.into(), alias: "MacBook Pro".into(), fingerprint: MAC_FP.into(), port: 53317, lan_hosts: vec![], protocol: 1 };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs();
    let prov = Provisioning::issue(target, Some(Remote { url: url.clone(), cert_sha256: None }), now, 600).unwrap();

    let (mac, mut mac_rx) = agent::spawn(config(&url, MAC_FP, "macos"));
    until(&mut mac_rx, "mac", |e| matches!(e, AgentEvent::Signal { state: agent::SignalState::Connected, .. }).then_some(())).await;
    mac.send(Command::SetProvisions(vec![HostProvision {
        id: prov.enrollment_id.clone(),
        secret: prov.secret.clone(),
        expires_at: prov.expires_at,
        used_by: None,
        rejected: false,
    }]));

    let (win, mut win_rx) = agent::spawn(config(&url, WIN_FP, "windows"));
    win.send(Command::EnrollJoin(Box::new(prov.clone())));
    until(&mut win_rx, "win", |e| matches!(e, AgentEvent::EnrollClient(ClientStatus::Exchanging)).then_some(())).await;

    let id = until(&mut mac_rx, "mac", |e| match e {
        AgentEvent::Enroll(HostEvent::Verify { id, peer, transport, .. }) => {
            assert_eq!(peer.fingerprint, WIN_FP);
            assert_eq!(*transport, nb_remote::enroll::Transport::Remote);
            Some(id.clone())
        }
        _ => None,
    })
    .await;
    mac.send(Command::EnrollDecide { id, accept: true });
    let mac_key = until(&mut mac_rx, "mac", |e| match e {
        AgentEvent::Enroll(HostEvent::Enrolled { key, .. }) => Some(key.clone()),
        _ => None,
    })
    .await;
    let win_key = until(&mut win_rx, "win", |e| match e {
        AgentEvent::EnrollClient(ClientStatus::Done { peer, key }) => {
            assert_eq!(peer.fingerprint, MAC_FP);
            Some(key.clone())
        }
        AgentEvent::EnrollClient(ClientStatus::Failed(r)) => panic!("windows failed: {r}"),
        _ => None,
    })
    .await;
    assert_eq!(mac_key, win_key);
}
