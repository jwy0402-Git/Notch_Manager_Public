//! Signaling 상태 기계(입출력 없음 — 테스트 가능).
//!
//! 서버가 아는 것: 연결 ID, room ID(불투명), member 태그(불투명), nameplate(2~4자리 숫자), 봉인 데이터 길이.
//! 서버가 모르는 것: 페어링 비밀 K, 등록 코드 전체, 기기 이름·지문, SDP·ICE 후보 내용, 파일.

use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

use nb_signal_proto::{
    is_member_tag, is_nameplate, is_room_id, ClientMessage, ErrorCode, RoomJoin, ServerMessage, MAX_MEMBERS_PER_ROOM,
    MAX_ROOMS_PER_CONNECTION, PROTOCOL_VERSION,
};

use crate::turn_auth::TurnIssuer;

pub type ConnId = u64;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    Send(ConnId, ServerMessage),
    Close(ConnId),
}

pub struct Policy {
    pub access_key: Option<String>,
    pub stun_urls: Vec<String>,
    pub turn: Option<TurnIssuer>,
    pub nameplate_ttl: Duration,
}

#[derive(Default)]
struct Conn {
    authed: bool,
    rooms: HashSet<(String, String)>,
    nameplates: HashSet<String>,
}

struct Nameplate {
    owner: ConnId,
    claimer: Option<ConnId>,
    expires: Instant,
}

#[derive(Default)]
pub struct Hub {
    conns: HashMap<ConnId, Conn>,
    /// room → [(member, conn)]
    rooms: HashMap<String, Vec<(String, ConnId)>>,
    nameplates: HashMap<String, Nameplate>,
}

const MAX_OPEN_NAMEPLATES_PER_CONN: usize = 2;

impl Hub {
    pub fn connect(&mut self, id: ConnId) {
        self.conns.insert(id, Conn::default());
    }

    pub fn connection_count(&self) -> usize {
        self.conns.len()
    }

    pub fn room_count(&self) -> usize {
        self.rooms.len()
    }

    pub fn disconnect(&mut self, id: ConnId) -> Vec<Action> {
        let mut out = Vec::new();
        let Some(conn) = self.conns.remove(&id) else { return out };
        for (room, member) in conn.rooms {
            self.remove_member(&room, &member, id, &mut out);
        }
        for np in conn.nameplates {
            self.close_nameplate(&np, Some(id), "peer_left", &mut out);
        }
        // 이 연결이 claim만 한 nameplate
        let claimed: Vec<String> =
            self.nameplates.iter().filter(|(_, n)| n.claimer == Some(id)).map(|(k, _)| k.clone()).collect();
        for np in claimed {
            self.close_nameplate(&np, Some(id), "peer_left", &mut out);
        }
        out
    }

    pub fn handle(&mut self, id: ConnId, msg: ClientMessage, now: Instant, unix_now: u64, policy: &Policy) -> Vec<Action> {
        let mut out = Vec::new();
        let authed = self.conns.get(&id).map(|c| c.authed).unwrap_or(false);
        match msg {
            ClientMessage::Hello { v, access_key, .. } => {
                if v != PROTOCOL_VERSION {
                    out.push(err(id, ErrorCode::UnsupportedVersion, "protocol version"));
                    out.push(Action::Close(id));
                } else if policy.access_key.as_ref().is_some_and(|k| access_key.as_deref() != Some(k.as_str())) {
                    out.push(err(id, ErrorCode::Unauthorized, "access key"));
                    out.push(Action::Close(id));
                } else if let Some(conn) = self.conns.get_mut(&id) {
                    conn.authed = true;
                    out.push(Action::Send(
                        id,
                        ServerMessage::Welcome { v: PROTOCOL_VERSION, stun: policy.stun_urls.clone(), turn: policy.turn.is_some() },
                    ));
                }
            }
            _ if !authed => {
                out.push(err(id, ErrorCode::Unauthorized, "hello first"));
                out.push(Action::Close(id));
            }
            ClientMessage::Join { rooms } => self.join(id, rooms, &mut out),
            ClientMessage::Leave { rooms } => {
                for room in rooms {
                    let member = self.conns.get(&id).and_then(|c| c.rooms.iter().find(|(r, _)| *r == room).map(|(_, m)| m.clone()));
                    if let Some(member) = member {
                        if let Some(c) = self.conns.get_mut(&id) {
                            c.rooms.remove(&(room.clone(), member.clone()));
                        }
                        self.remove_member(&room, &member, id, &mut out);
                    }
                }
            }
            ClientMessage::Send { room, data } => {
                let others = self.others_in(&room, id);
                match others {
                    None => out.push(err(id, ErrorCode::BadRequest, "not a member")),
                    Some(list) if list.is_empty() => out.push(err(id, ErrorCode::PeerAbsent, "peer offline")),
                    Some(list) => {
                        for other in list {
                            out.push(Action::Send(other, ServerMessage::Msg { room: room.clone(), data: data.clone() }));
                        }
                    }
                }
            }
            ClientMessage::Turn { room } => match (self.others_in(&room, id), policy.turn.as_ref()) {
                (_, None) => out.push(err(id, ErrorCode::TurnUnavailable, "server has no TURN")),
                (None, _) => out.push(err(id, ErrorCode::BadRequest, "not a member")),
                (Some(list), _) if list.is_empty() => out.push(err(id, ErrorCode::PeerAbsent, "peer offline")),
                (Some(_), Some(issuer)) => {
                    let (username, credential) = issuer.issue(unix_now);
                    out.push(Action::Send(
                        id,
                        ServerMessage::TurnCreds { room, urls: issuer.urls.clone(), username, credential, ttl: issuer.ttl_secs },
                    ));
                }
            },
            ClientMessage::PakeOpen => self.pake_open(id, now, policy, &mut out),
            ClientMessage::PakeClaim { nameplate } => self.pake_claim(id, &nameplate, now, &mut out),
            ClientMessage::PakeMsg { nameplate, data } => {
                let target = self.nameplates.get(&nameplate).and_then(|n| match (n.owner == id, n.claimer) {
                    (true, Some(c)) => Some(c),
                    (false, Some(c)) if c == id => Some(n.owner),
                    _ => None,
                });
                match target {
                    Some(t) => out.push(Action::Send(t, ServerMessage::PakeMsg { nameplate, data })),
                    None => out.push(err(id, ErrorCode::NameplateUnknown, "nameplate")),
                }
            }
            ClientMessage::PakeClose { nameplate } => {
                let involved = self.nameplates.get(&nameplate).is_some_and(|n| n.owner == id || n.claimer == Some(id));
                if involved {
                    self.close_nameplate(&nameplate, Some(id), "closed", &mut out);
                }
            }
            ClientMessage::Ping => out.push(Action::Send(id, ServerMessage::Pong)),
        }
        out
    }

    /// 만료된 nameplate를 닫는다(주기 호출).
    pub fn sweep(&mut self, now: Instant) -> Vec<Action> {
        let mut out = Vec::new();
        let expired: Vec<String> = self.nameplates.iter().filter(|(_, n)| n.expires <= now).map(|(k, _)| k.clone()).collect();
        for np in expired {
            self.close_nameplate(&np, None, "expired", &mut out);
        }
        out
    }

    fn join(&mut self, id: ConnId, rooms: Vec<RoomJoin>, out: &mut Vec<Action>) {
        let current = self.conns.get(&id).map(|c| c.rooms.len()).unwrap_or(0);
        if rooms.iter().any(|r| !is_room_id(&r.room) || !is_member_tag(&r.member)) {
            out.push(err(id, ErrorCode::BadRequest, "room or member format"));
            return;
        }
        if current + rooms.len() > MAX_ROOMS_PER_CONNECTION {
            out.push(err(id, ErrorCode::TooManyRooms, "room limit"));
            return;
        }
        for RoomJoin { room, member } in rooms {
            let entries = self.rooms.entry(room.clone()).or_default();
            // 같은 기기(member)의 이전 연결은 대신한다.
            let replaced: Vec<ConnId> = entries.iter().filter(|(m, c)| *m == member && *c != id).map(|(_, c)| *c).collect();
            entries.retain(|(m, _)| *m != member);
            let distinct: HashSet<&String> = entries.iter().map(|(m, _)| m).collect();
            if distinct.len() >= MAX_MEMBERS_PER_ROOM {
                out.push(err(id, ErrorCode::RoomFull, "room full"));
                continue;
            }
            entries.push((member.clone(), id));
            let others: Vec<ConnId> = entries.iter().filter(|(m, _)| *m != member).map(|(_, c)| *c).collect();
            for old in replaced {
                if let Some(c) = self.conns.get_mut(&old) {
                    c.rooms.remove(&(room.clone(), member.clone()));
                }
            }
            if let Some(c) = self.conns.get_mut(&id) {
                c.rooms.insert((room.clone(), member));
            }
            out.push(Action::Send(id, ServerMessage::Presence { room: room.clone(), peers: others.len() as u32 }));
            for other in others {
                out.push(Action::Send(other, ServerMessage::Presence { room: room.clone(), peers: 1 }));
            }
        }
    }

    fn remove_member(&mut self, room: &str, member: &str, id: ConnId, out: &mut Vec<Action>) {
        let Some(entries) = self.rooms.get_mut(room) else { return };
        let before = entries.len();
        entries.retain(|(m, c)| !(m == member && *c == id));
        if entries.len() == before {
            return;
        }
        let others: Vec<ConnId> = entries.iter().map(|(_, c)| *c).collect();
        if entries.is_empty() {
            self.rooms.remove(room);
        }
        for other in others {
            out.push(Action::Send(other, ServerMessage::Presence { room: room.to_string(), peers: 0 }));
        }
    }

    /// 요청자가 room의 member가 아니면 None, 맞으면 다른 member 연결들.
    fn others_in(&self, room: &str, id: ConnId) -> Option<Vec<ConnId>> {
        let entries = self.rooms.get(room)?;
        let mine = entries.iter().find(|(_, c)| *c == id)?.0.clone();
        Some(entries.iter().filter(|(m, _)| *m != mine).map(|(_, c)| *c).collect())
    }

    fn pake_open(&mut self, id: ConnId, now: Instant, policy: &Policy, out: &mut Vec<Action>) {
        let open = self.conns.get(&id).map(|c| c.nameplates.len()).unwrap_or(0);
        if open >= MAX_OPEN_NAMEPLATES_PER_CONN {
            out.push(err(id, ErrorCode::RateLimited, "too many open codes"));
            return;
        }
        let Some(np) = self.free_nameplate() else {
            out.push(err(id, ErrorCode::RateLimited, "no nameplate available"));
            return;
        };
        self.nameplates.insert(np.clone(), Nameplate { owner: id, claimer: None, expires: now + policy.nameplate_ttl });
        if let Some(c) = self.conns.get_mut(&id) {
            c.nameplates.insert(np.clone());
        }
        out.push(Action::Send(id, ServerMessage::PakeOpened { nameplate: np, expires_in: policy.nameplate_ttl.as_secs() }));
    }

    /// 짧은 번호부터 쓴다(10~99 → 100~999 → 1000~9999).
    fn free_nameplate(&self) -> Option<String> {
        use rand::Rng;
        let mut rng = rand::thread_rng();
        for (lo, hi) in [(10u32, 99u32), (100, 999), (1000, 9999)] {
            for _ in 0..64 {
                let candidate = rng.gen_range(lo..=hi).to_string();
                if !self.nameplates.contains_key(&candidate) {
                    return Some(candidate);
                }
            }
        }
        None
    }

    fn pake_claim(&mut self, id: ConnId, nameplate: &str, now: Instant, out: &mut Vec<Action>) {
        if !is_nameplate(nameplate) {
            out.push(err(id, ErrorCode::BadRequest, "nameplate format"));
            return;
        }
        match self.nameplates.get_mut(nameplate) {
            Some(n) if n.expires > now && n.claimer.is_none() && n.owner != id => {
                // 한 번만 claim할 수 있다 — 코드 추측은 nameplate당 1회로 제한된다.
                n.claimer = Some(id);
                let owner = n.owner;
                out.push(Action::Send(owner, ServerMessage::PakePeer { nameplate: nameplate.to_string() }));
                out.push(Action::Send(id, ServerMessage::PakePeer { nameplate: nameplate.to_string() }));
            }
            Some(n) if n.claimer.is_some() => out.push(err(id, ErrorCode::NameplateTaken, "already used")),
            _ => out.push(err(id, ErrorCode::NameplateUnknown, "unknown or expired")),
        }
    }

    fn close_nameplate(&mut self, np: &str, by: Option<ConnId>, reason: &str, out: &mut Vec<Action>) {
        let Some(n) = self.nameplates.remove(np) else { return };
        if let Some(c) = self.conns.get_mut(&n.owner) {
            c.nameplates.remove(np);
        }
        for party in [Some(n.owner), n.claimer].into_iter().flatten() {
            if Some(party) != by {
                out.push(Action::Send(party, ServerMessage::PakeClosed { nameplate: np.to_string(), reason: reason.to_string() }));
            }
        }
    }
}

fn err(id: ConnId, code: ErrorCode, message: &str) -> Action {
    Action::Send(id, ServerMessage::Error { code, message: message.to_string() })
}
