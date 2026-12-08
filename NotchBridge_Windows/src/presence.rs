//! 기기 연결·해제 알림(v0.1.3 B13 실기 수리 6) — Mac(노치 섬광)과 같은 규칙으로 Windows 알림을 띄운다.
//!
//! 실기(2026-11-26): Mac 쪽은 케이블 연결·해제가 바로 보이는데, PC 쪽은 알림이 전혀 없었고 케이블을 뽑은 뒤에도 "연결됨"이 그대로였다.
//! 판정만 한다(화면·알림 없음). 규칙(사용자 결정 — Mac과 같다):
//! - 연결은 모든 길(케이블·같은 네트워크·원격), 해제는 바로 알 수 있는 케이블·원격만(같은 네트워크 해제는 5분 늦게 알 수 있어 알리지 않는다).
//! - 케이블이 꽂혔다는 것만으로 연결이라 하지 않는다 — "확인 중"은 알리지 않고, 상대가 실제로 응답하면 연결.
//! - 앱 시작 직후에는 지금 상태를 기준으로만 잡는다. 해제는 잠시(케이블 1초, 원격 5초) 그대로일 때만, 케이블이 꽂힌 채 조용해진 것은 "응답 없음"으로 5초 뒤.
//! - 같은 기기의 같은 알림은 3초 안에 되풀이하지 않는다.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use crate::core::{ConnectionState, PeerView};

/// 기기가 지금 닿는 길.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Path {
    Cable,
    Lan,
    Remote,
    /// 케이블은 살아 있지만 아직 응답 전.
    Checking,
}

impl Path {
    fn connected(self) -> bool {
        self != Path::Checking
    }
    fn hard_edge(self) -> bool {
        matches!(self, Path::Cable | Path::Remote)
    }
}

/// 띄울 알림 하나.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Notice {
    pub title: String,
    pub body: String,
}

/// 화면에 보이는 기기 상태 → 길(닿지 않으면 None).
pub fn path_of(peer: &PeerView) -> Option<Path> {
    match peer.state {
        ConnectionState::Connected | ConnectionState::Transferring => Some(match peer.path.as_str() {
            "Cable Direct" => Path::Cable,
            "Local Direct" => Path::Lan,
            _ => Path::Remote,
        }),
        ConnectionState::Connecting if peer.path == "Cable Checking" => Some(Path::Checking),
        _ => None,
    }
}

#[derive(Default)]
pub struct Notifier {
    committed: HashMap<String, Path>,
    names: HashMap<String, String>,
    quiet_until: Option<Instant>,
    /// 해제를 기다리는 기기 — 지문 → (잃은 길, 언제부터, 얼마나, 케이블이 꽂힌 채 조용해진 것인지).
    pending: HashMap<String, (Path, Instant, Duration, bool)>,
    last: HashMap<(String, &'static str), Instant>,
}

const COOLDOWN: Duration = Duration::from_secs(3);
const QUIET_HOLD: Duration = Duration::from_secs(5);

fn hold(path: Path) -> Duration {
    if path == Path::Remote { Duration::from_secs(5) } else { Duration::from_secs(1) }
}

impl Notifier {
    /// 이때까지는 기준만 잡는다(앱 시작).
    pub fn silence(&mut self, until: Instant) {
        self.quiet_until = Some(until);
        self.pending.clear();
    }

    /// 지금 상태를 넣는다 — 연결 알림(있으면). 해제는 `due`.
    pub fn update(&mut self, peers: &[PeerView], now: Instant) -> Vec<Notice> {
        let current: HashMap<String, Path> = peers.iter().filter_map(|p| path_of(p).map(|path| (p.fingerprint.clone(), path))).collect();
        for p in peers {
            self.names.insert(p.fingerprint.clone(), p.alias.clone());
        }
        if self.quiet_until.is_some_and(|t| now < t) {
            self.committed = current;
            self.pending.clear();
            return vec![];
        }
        self.quiet_until = None;
        let mut connected: Vec<(String, Path)> = vec![];
        for (fp, &path) in &current {
            let before = self.committed.get(fp).copied();
            if before == Some(path) {
                self.pending.remove(fp);
                continue;
            }
            if path.connected() {
                if before == Some(Path::Cable) && path != Path::Cable {
                    // 케이블에서 같은 네트워크·원격으로 — 케이블 해제 후보.
                    self.pending.entry(fp.clone()).or_insert((Path::Cable, now, hold(Path::Cable), false));
                    continue;
                }
                self.pending.remove(fp);
                let new = before.is_none() || before == Some(Path::Checking) || (path == Path::Cable && before != Some(Path::Cable)) || (before == Some(Path::Lan) && path == Path::Remote);
                if new {
                    connected.push((fp.clone(), path));
                }
                self.committed.insert(fp.clone(), path);
            } else if let Some(before) = before {
                if before.hard_edge() {
                    // 케이블이 꽂힌 채 상대가 조용해졌다 — 뽑은 것이 아니다.
                    self.pending.entry(fp.clone()).or_insert((before, now, QUIET_HOLD, true));
                } else {
                    self.committed.insert(fp.clone(), path);
                }
            } else {
                // 케이블만 살아났다(응답 전) — 알리지 않는다(화면에는 "케이블 감지 · 확인 중").
                self.committed.insert(fp.clone(), path);
            }
        }
        let gone: Vec<(String, Path)> = self.committed.iter().filter(|(fp, _)| !current.contains_key(*fp)).map(|(fp, p)| (fp.clone(), *p)).collect();
        for (fp, before) in gone {
            if before.hard_edge() {
                self.pending.entry(fp).or_insert((before, now, hold(before), false));
            } else {
                self.committed.remove(&fp);
            }
        }
        let fresh: Vec<(String, Path)> = connected.into_iter().filter(|(fp, _)| self.allowed(fp, "connected", now)).collect();
        fresh
            .into_iter()
            .map(|(fp, path)| {
                let name = self.name(&fp);
                let body = match path {
                    Path::Cable => format!("{name} · 케이블 연결됨"),
                    Path::Lan => format!("{name} · 같은 네트워크로 연결됨"),
                    Path::Remote => format!("{name} · 원격 연결됨"),
                    Path::Checking => format!("{name} · 연결됨"),
                };
                Notice { title: "기기 연결됨".into(), body }
            })
            .collect()
    }

    /// 해제를 기다린 시간이 지난 기기 — 해제·응답 없음 알림. `peers`는 지금 상태.
    pub fn due(&mut self, peers: &[PeerView], now: Instant) -> Vec<Notice> {
        let current: HashMap<String, Path> = peers.iter().filter_map(|p| path_of(p).map(|path| (p.fingerprint.clone(), path))).collect();
        let ready: Vec<(String, (Path, Instant, Duration, bool))> =
            self.pending.iter().filter(|(_, (_, since, hold, _))| now.duration_since(*since) >= *hold).map(|(fp, v)| (fp.clone(), *v)).collect();
        let mut out = vec![];
        for (fp, (lost, _, _, quiet)) in ready {
            self.pending.remove(&fp);
            let path = current.get(&fp).copied();
            if path == Some(lost) {
                continue;
            }
            if quiet && path == Some(Path::Checking) {
                self.committed.insert(fp.clone(), Path::Checking);
                if self.allowed(&fp, "silent", now) {
                    out.push(Notice { title: "응답 없음".into(), body: format!("{} · 응답 없음(케이블은 꽂혀 있음)", self.name(&fp)) });
                }
                continue;
            }
            if let Some(p) = path
                && p.connected()
                && lost != Path::Cable
            {
                // 원격은 끊겼지만 같은 네트워크로 닿는다 — 연결은 이어져 있다.
                self.committed.insert(fp.clone(), p);
                continue;
            }
            match path {
                Some(p) => self.committed.insert(fp.clone(), p),
                None => self.committed.remove(&fp),
            };
            if self.allowed(&fp, "disconnected", now) {
                let body = if lost == Path::Cable { format!("{} · 케이블 연결 해제", self.name(&fp)) } else { format!("{} · 원격 연결 해제", self.name(&fp)) };
                out.push(Notice { title: "기기 연결 해제".into(), body });
            }
        }
        out
    }

    fn name(&self, fp: &str) -> String {
        self.names.get(fp).cloned().unwrap_or_else(|| "기기".into())
    }

    fn allowed(&mut self, fp: &str, kind: &'static str, now: Instant) -> bool {
        let key = (fp.to_string(), kind);
        if self.last.get(&key).is_some_and(|t| now.duration_since(*t) < COOLDOWN) {
            return false;
        }
        self.last.insert(key, now);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn peer(state: ConnectionState, path: &str) -> PeerView {
        PeerView { fingerprint: "MAC".into(), alias: "MacBook Pro".into(), platform: Some("macos".into()), state, path: path.into(), remote_enrolled: true, detail: None, workspace: false, workspace_requested: false, display_active: false }
    }

    fn bodies(n: &[Notice]) -> Vec<String> {
        n.iter().map(|x| x.body.clone()).collect()
    }

    #[test]
    fn startup_is_quiet_then_cable_connect_and_unplug_are_announced() {
        let t0 = Instant::now();
        let mut n = Notifier::default();
        n.silence(t0 + Duration::from_secs(8));
        assert!(n.update(&[peer(ConnectionState::Connected, "Cable Direct")], t0).is_empty(), "already connected at start");
        // 뽑음 → 1초 그대로 → 해제.
        let s = t0 + Duration::from_secs(20);
        assert!(n.update(&[peer(ConnectionState::TrustedOffline, "Offline")], s).is_empty());
        assert!(n.due(&[peer(ConnectionState::TrustedOffline, "Offline")], s + Duration::from_millis(500)).is_empty());
        assert_eq!(bodies(&n.due(&[peer(ConnectionState::TrustedOffline, "Offline")], s + Duration::from_millis(1100))), vec!["MacBook Pro · 케이블 연결 해제"]);
        // 꽂음 → 확인 중(알리지 않음) → 응답 → 연결.
        let r = s + Duration::from_secs(30);
        assert!(n.update(&[peer(ConnectionState::Connecting, "Cable Checking")], r).is_empty());
        assert_eq!(bodies(&n.update(&[peer(ConnectionState::Connected, "Cable Direct")], r + Duration::from_secs(20))), vec!["MacBook Pro · 케이블 연결됨"]);
    }

    #[test]
    fn a_quiet_mac_with_the_cable_in_is_no_response_not_unplugged_and_lan_loss_is_silent() {
        let t0 = Instant::now();
        let mut n = Notifier::default();
        assert_eq!(bodies(&n.update(&[peer(ConnectionState::Connected, "Cable Direct")], t0)), vec!["MacBook Pro · 케이블 연결됨"]);
        let q = t0 + Duration::from_secs(60);
        assert!(n.update(&[peer(ConnectionState::Connecting, "Cable Checking")], q).is_empty());
        assert!(n.due(&[peer(ConnectionState::Connecting, "Cable Checking")], q + Duration::from_millis(1200)).is_empty(), "not an unplug");
        assert_eq!(bodies(&n.due(&[peer(ConnectionState::Connecting, "Cable Checking")], q + Duration::from_secs(5))), vec!["MacBook Pro · 응답 없음(케이블은 꽂혀 있음)"]);
        // 같은 네트워크 연결은 알리고, 그 해제는 알리지 않는다.
        let mut lan = Notifier::default();
        assert_eq!(bodies(&lan.update(&[peer(ConnectionState::Connected, "Local Direct")], t0)), vec!["MacBook Pro · 같은 네트워크로 연결됨"]);
        assert!(lan.update(&[peer(ConnectionState::TrustedOffline, "Offline")], t0 + Duration::from_secs(10)).is_empty());
        assert!(lan.due(&[peer(ConnectionState::TrustedOffline, "Offline")], t0 + Duration::from_secs(100)).is_empty());
    }

    #[test]
    fn a_short_blip_is_silent_and_repeats_are_damped() {
        let t0 = Instant::now();
        let mut n = Notifier::default();
        assert_eq!(n.update(&[peer(ConnectionState::Connected, "Cable Direct")], t0).len(), 1);
        let b = t0 + Duration::from_secs(10);
        assert!(n.update(&[peer(ConnectionState::TrustedOffline, "Offline")], b).is_empty());
        assert!(n.update(&[peer(ConnectionState::Connected, "Cable Direct")], b + Duration::from_millis(500)).is_empty(), "back within the hold");
        assert!(n.due(&[peer(ConnectionState::Connected, "Cable Direct")], b + Duration::from_secs(2)).is_empty());
        assert_eq!(path_of(&peer(ConnectionState::TrustedOffline, "Offline")), None);
        assert_eq!(path_of(&peer(ConnectionState::Connected, "Encrypted Relay")), Some(Path::Remote));
    }
}
