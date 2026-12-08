//! UDP 멀티캐스트 탐색(224.0.0.167:53317, TTL 1) — 같은 LAN 안에서만. 다른 망은 원격 경로(nb-remote)가 맡는다.
//! SO_REUSEADDR(+유닉스 SO_REUSEPORT)로 같은 포트를 쓰는 다른 LocalSend 앱과 함께 묶일 수 있다.
//!
//! 인터페이스별 가입·송신(v0.1.3 B12): `INADDR_ANY`로 가입하고 그냥 보내면 커널이 고른 한 인터페이스(보통 기본 경로 = Wi-Fi·사내망)로만
//! 오간다. Thunderbolt·USB4 케이블 링크는 기본 경로가 아니라서 그쪽으로는 알림이 가지 않았다. 그래서 켜져 있는 IPv4 인터페이스마다
//! 그룹에 가입하고, 알림을 인터페이스마다 한 번씩 보낸다(`IP_MULTICAST_IF`). 케이블은 앱이 켜진 뒤 꽂히므로 보낼 때마다 다시 훑는다.

use std::collections::HashSet;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Arc, Mutex};

use socket2::{Domain, Protocol, SockRef, Socket, Type};
use tokio::net::UdpSocket;

use crate::dto::{Announcement, DEFAULT_PORT, MULTICAST_GROUP};
use crate::Error;

pub struct Discovery {
    socket: Arc<UdpSocket>,
    group: SocketAddr,
    /// 그룹에 가입한 인터페이스 주소.
    joined: Mutex<HashSet<Ipv4Addr>>,
    /// `IP_MULTICAST_IF`를 바꾸고 보내는 동안 다른 송신이 끼지 않게.
    sending: tokio::sync::Mutex<()>,
}

impl Discovery {
    pub fn bind(port: u16) -> Result<Self, Error> {
        let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
        socket.set_reuse_address(true)?;
        #[cfg(unix)]
        socket.set_reuse_port(true)?;
        socket.bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, port).into())?;
        let group = Ipv4Addr::from(MULTICAST_GROUP);
        socket.join_multicast_v4(&group, &Ipv4Addr::UNSPECIFIED)?;
        socket.set_multicast_ttl_v4(1)?;
        socket.set_multicast_loop_v4(true)?;
        socket.set_nonblocking(true)?;
        let socket = Arc::new(UdpSocket::from_std(socket.into())?);
        Ok(Self { socket, group: SocketAddr::V4(SocketAddrV4::new(group, port)), joined: Mutex::new(HashSet::new()), sending: tokio::sync::Mutex::new(()) })
    }

    pub fn default_port() -> u16 {
        DEFAULT_PORT
    }

    /// 아직 가입하지 않은 인터페이스(주소)로 그룹에 가입한다. 실패(이미 가입·사라진 주소)는 넘어간다.
    pub fn join(&self, interfaces: &[Ipv4Addr]) {
        let SocketAddr::V4(group) = self.group else { return };
        let mut joined = self.joined.lock().unwrap();
        for ip in interfaces.iter().filter(|ip| !ip.is_loopback() && !ip.is_unspecified()) {
            if joined.contains(ip) {
                continue;
            }
            match SockRef::from(&*self.socket).join_multicast_v4(group.ip(), ip) {
                Ok(()) => {
                    joined.insert(*ip);
                }
                Err(e) => log::debug!("[NotchBridge] discovery join on {ip}: {e}"),
            }
        }
    }

    /// 알림을 보낸다. `interfaces`가 비어 있으면 커널이 고른 인터페이스로 한 번, 아니면 인터페이스마다 한 번(먼저 가입한다).
    /// 하나라도 보냈으면 true.
    pub async fn send_on(&self, announcement: &Announcement, interfaces: &[Ipv4Addr]) -> bool {
        let Ok(data) = serde_json::to_vec(announcement) else { return false };
        let targets: Vec<Ipv4Addr> = interfaces.iter().copied().filter(|ip| !ip.is_loopback() && !ip.is_unspecified()).collect();
        if targets.is_empty() {
            return self.socket.send_to(&data, self.group).await.map(|n| n == data.len()).unwrap_or(false);
        }
        self.join(&targets);
        let _turn = self.sending.lock().await;
        let mut any = false;
        for ip in targets {
            if SockRef::from(&*self.socket).set_multicast_if_v4(&ip).is_err() {
                continue;
            }
            any |= self.socket.send_to(&data, self.group).await.map(|n| n == data.len()).unwrap_or(false);
        }
        let _ = SockRef::from(&*self.socket).set_multicast_if_v4(&Ipv4Addr::UNSPECIFIED);
        any
    }

    pub async fn send(&self, announcement: &Announcement) -> bool {
        self.send_on(announcement, &[]).await
    }

    /// 한 상대에게 직접(유니캐스트) 보낸다 — 멀티캐스트 알림에 대한 답. 방화벽이 들어오는 연결을 막는 PC도
    /// "자기가 보낸 멀티캐스트에 대한 유니캐스트 응답"은 받을 수 있다.
    pub async fn send_to(&self, announcement: &Announcement, target: SocketAddr) -> bool {
        let Ok(data) = serde_json::to_vec(announcement) else { return false };
        self.socket.send_to(&data, target).await.map(|n| n == data.len()).unwrap_or(false)
    }

    /// 받은 탐색 메시지를 콜백으로 넘긴다(작업이 끝날 때까지).
    pub fn listen(&self, on: impl Fn(Announcement, String) + Send + Sync + 'static) -> tokio::task::JoinHandle<()> {
        let socket = self.socket.clone();
        tokio::spawn(async move {
            let mut buf = vec![0u8; 8192];
            loop {
                let Ok((n, from)) = socket.recv_from(&mut buf).await else { continue };
                if let Ok(a) = serde_json::from_slice::<Announcement>(&buf[..n]) {
                    on(a, from.ip().to_string());
                }
            }
        })
    }
}
