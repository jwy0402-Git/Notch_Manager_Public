//! 개인용 설치의 자동 등록 — 사전 설정된 Mac 한 대와 사용자 입력 없이 서로 신뢰한다(Addendum §5.1).
//!
//! 순서: 같은 LAN(탐색된 주소 → 마지막 주소 → 사전 설정 힌트)에서 Mac HTTPS `POST /api/notchbridge/v1/enroll`
//! → 안 되면 원격 서버의 등록 room → 그래도 안 되면 간격을 늘려 다시 시도한다.
//! - 모든 HTTPS 연결은 사전 설정된 Mac 지문으로 고정한다. 주소는 힌트일 뿐이다.
//! - Windows는 상대 신원이 사전 설정된 Mac일 때만 자동 승인하고, Mac 사용자가 한 번 승인한다.
//! - 원인을 확인한 경우에만 그 원인을 표시하고, 아니면 일반 연결 실패로 둔다(§3.4·§6.3).

use std::sync::Arc;
use std::time::{Duration, Instant};

use nb_localsend::client::Client;
use nb_localsend::service::Service;
use nb_remote::agent::{Agent, Command};
use nb_remote::crypto::PairKey;
use nb_remote::enroll::{ClientStatus, EnrollClient};
use nb_remote::pairing::PairIdentity;
use nb_remote::provision::Provisioning;
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, Notify};

use crate::store::Store;

pub const ENROLL_PATH: &str = "/api/notchbridge/v1/enroll";
/// Mac 사용자가 승인할 때까지 기다리는 최대 시간(그 뒤에는 다시 시도 순서로 돌아간다).
const APPROVAL_WAIT: Duration = Duration::from_secs(15 * 60);
const POLL: Duration = Duration::from_millis(800);

/// 연결할 수 없는 원인(Addendum §3.4 — 자체 원격 기준 의미).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Issue {
    /// 원격 서버가 설정되지 않음(Addendum "VPN Not Installed"에 해당).
    RemoteNotConfigured,
    /// 서버가 접근을 거부(Addendum "VPN Authentication Required").
    ServerAuthRequired,
    MacUnreachable,
    /// Mac에는 닿았지만 NotchBridge가 응답하지 않음.
    ServiceUnavailable,
    /// Mac 사용자의 승인 대기.
    TrustPending,
    CertificateMismatch,
    NetworkRestricted,
    /// 설치 파일의 등록 기간이 지남(Mac 판정).
    Expired,
    /// Mac에서 거부.
    Rejected,
    /// 이 설치 파일의 등록 정보를 다른 PC가 이미 사용.
    AlreadyUsed,
    /// Mac에 이 설치 파일의 등록 정보가 없음(취소됐거나 다른 Mac).
    NotPending,
    /// 응답한 기기가 사전 설정된 Mac이 아님.
    WrongMac,
    Unknown,
}

impl Issue {
    /// 다시 시도해도 결과가 같은 원인 — 자동 재시도를 멈추고 사용자에게 알린다.
    pub fn is_final(self) -> bool {
        matches!(self, Issue::Expired | Issue::Rejected | Issue::AlreadyUsed | Issue::NotPending | Issue::WrongMac)
    }

    pub fn from_reason(reason: &str) -> Self {
        match reason {
            "provisioning expired" => Issue::Expired,
            "enrollment rejected" | "rejected on the other device" => Issue::Rejected,
            "unknown enrollment" | "provisioning withdrawn" => Issue::NotPending,
            "peer is not the provisioned Mac" => Issue::WrongMac,
            "remote server not configured" => Issue::RemoteNotConfigured,
            "enrollment busy" => Issue::TrustPending,
            r if r.contains("another device") => Issue::AlreadyUsed,
            _ => Issue::Unknown,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum EnrollView {
    /// 사전 설정 없음(일반 설치 — 수동 등록).
    NotProvisioned,
    Searching { attempt: u32 },
    /// Mac 화면에서 승인을 기다리는 중 — 두 화면에 같은 확인 코드.
    AwaitingMac { sas: String, via: String },
    Enrolled { alias: String },
    /// `retrying`이면 자동으로 다시 시도한다.
    Failed { issue: Issue, retrying: bool },
}

#[derive(Serialize)]
struct EnrollRequest<'a> {
    id: &'a str,
    session: &'a str,
    frames: Vec<String>,
}

#[derive(Deserialize, Default)]
struct EnrollReply {
    #[serde(default)]
    frames: Vec<String>,
    #[serde(default)]
    error: Option<String>,
}

pub enum Outcome {
    /// 등록 완료 — LAN이면 실제로 응답한 Mac 주소(첫 전송 후보로 기억한다).
    Done(PairIdentity, PairKey, Option<(String, u16)>),
    /// 다시 시도해도 같은 결과.
    Final(Issue),
    /// 이 경로로는 안 됨 — 다른 경로·나중에 다시.
    Unavailable(Issue),
}

/// LAN 후보: 탐색된 주소 → 신뢰 목록의 마지막 주소 → 사전 설정 힌트(`<호스트>.local`·LAN IP). 중복 제거.
pub fn lan_candidates(service: &Service, prov: &Provisioning) -> Vec<(String, u16)> {
    let fp = &prov.target.fingerprint;
    let mut out: Vec<(String, u16)> = Vec::new();
    let mut push = |host: String, port: u16| {
        if !host.is_empty() && port != 0 && !out.iter().any(|(h, p)| *h == host && *p == port) {
            out.push((host, port));
        }
    };
    for d in service.snapshot().devices.into_iter().filter(|d| d.fingerprint.eq_ignore_ascii_case(fp)) {
        push(d.address, d.port);
    }
    if let Some(t) = service.trust_store().get(fp)
        && let (Some(a), Some(p)) = (t.last_address, t.last_port) {
            push(a, p);
        }
    for h in &prov.target.lan_hosts {
        push(h.clone(), prov.target.port);
    }
    out
}

/// LAN 한 주소로 등록을 끝까지 진행한다(폴링).
pub async fn lan_session(client: &Client, host: &str, port: u16, prov: &Provisioning, me: PairIdentity, on_view: &(dyn Fn(EnrollView) + Sync)) -> Outcome {
    let mut enroll = EnrollClient::new(prov.clone(), me);
    let mut frames = enroll.start();
    let started = Instant::now();
    let mut answered = false;
    let mut misses = 0u32;
    loop {
        let request = EnrollRequest { id: enroll.enrollment_id(), session: &enroll.session.clone(), frames: std::mem::take(&mut frames) };
        let sent = request.frames.clone();
        match client.post_json_path(host, port, &prov.target.fingerprint, ENROLL_PATH, &request, Duration::from_secs(15)).await {
            Err(nb_localsend::Error::Tls(m)) if m.contains("fingerprint mismatch") => return Outcome::Unavailable(Issue::CertificateMismatch),
            Err(_) if !answered => return Outcome::Unavailable(Issue::MacUnreachable),
            Err(_) => {
                // 이미 대화 중이던 Mac이 잠깐 안 보임 — 몇 번 다시 시도한다(보낸 프레임은 다시 보낸다).
                misses += 1;
                if misses > 8 {
                    return Outcome::Unavailable(Issue::MacUnreachable);
                }
                frames = sent;
                tokio::time::sleep(POLL * 2).await;
                continue;
            }
            Ok(r) => {
                answered = true;
                misses = 0;
                match r.status {
                    200 => {
                        let reply: EnrollReply = serde_json::from_slice(&r.body).unwrap_or_default();
                        frames = enroll.on_frames(&reply.frames);
                        if let Some(reason) = reply.error {
                            enroll.fail(&reason);
                        }
                    }
                    404 => return Outcome::Final(Issue::NotPending),
                    429 => {
                        frames = sent;
                        tokio::time::sleep(Duration::from_secs(3)).await;
                    }
                    _ => return Outcome::Unavailable(Issue::ServiceUnavailable),
                }
            }
        }
        match enroll.status() {
            ClientStatus::Done { peer, key } => return Outcome::Done(peer.clone(), key.clone(), Some((host.to_string(), port))),
            ClientStatus::Failed(reason) => {
                let issue = Issue::from_reason(reason);
                return if issue.is_final() { Outcome::Final(issue) } else { Outcome::Unavailable(issue) };
            }
            ClientStatus::AwaitingMac { sas } => on_view(EnrollView::AwaitingMac { sas: sas.clone(), via: "lan".into() }),
            ClientStatus::Exchanging => {}
        }
        if started.elapsed() > APPROVAL_WAIT {
            return Outcome::Unavailable(Issue::TrustPending);
        }
        if frames.is_empty() {
            tokio::time::sleep(POLL).await;
        }
    }
}

/// 원격 서버의 등록 room에서 진행한다(Mac이 room에 있을 때만 시작된다).
pub async fn remote_session(agent: &Agent, statuses: &mut mpsc::UnboundedReceiver<ClientStatus>, prov: &Provisioning, on_view: &(dyn Fn(EnrollView) + Sync)) -> Outcome {
    while statuses.try_recv().is_ok() {}
    agent.send(Command::EnrollJoin(Box::new(prov.clone())));
    let started = Instant::now();
    let mut exchanging = false;
    loop {
        let limit = if exchanging { APPROVAL_WAIT } else { Duration::from_secs(45) };
        let remaining = limit.saturating_sub(started.elapsed());
        let status = match tokio::time::timeout(remaining, statuses.recv()).await {
            Ok(Some(s)) => s,
            _ => {
                agent.send(Command::EnrollStop);
                return Outcome::Unavailable(if exchanging { Issue::TrustPending } else { Issue::MacUnreachable });
            }
        };
        match status {
            ClientStatus::Exchanging => exchanging = true,
            ClientStatus::AwaitingMac { sas } => {
                exchanging = true;
                on_view(EnrollView::AwaitingMac { sas, via: "remote".into() });
            }
            ClientStatus::Done { peer, key } => return Outcome::Done(peer, key, None),
            ClientStatus::Failed(reason) => {
                agent.send(Command::EnrollStop);
                let issue = Issue::from_reason(&reason);
                return if issue.is_final() { Outcome::Final(issue) } else { Outcome::Unavailable(issue) };
            }
        }
    }
}

/// 등록 완료 콜백 — (상대 신원, 페어링 키, LAN에서 실제로 응답한 Mac 주소).
pub type EnrolledHook = Arc<dyn Fn(PairIdentity, PairKey, Option<(String, u16)>) + Send + Sync>;

pub struct Runner {
    pub store: Arc<Store>,
    pub service: Service,
    pub remote: Option<Agent>,
    pub me: PairIdentity,
    pub remote_statuses: mpsc::UnboundedReceiver<ClientStatus>,
    pub retry: Arc<Notify>,
    pub on_view: Arc<dyn Fn(EnrollView) + Send + Sync>,
    pub on_done: EnrolledHook,
}

impl Runner {
    /// 등록이 끝나거나 사전 설정이 없어질 때까지. 최종 원인이면 "다시 연결"을 기다린다.
    pub async fn run(mut self) {
        let mut attempt = 0u32;
        loop {
            let Some(prov) = self.store.pending_enrollment() else { return };
            let fp = prov.target.fingerprint.clone();
            if self.service.trust_store().is_trusted(&fp) && self.store.pair_keys().contains_key(&fp) {
                // 이미 등록된 같은 Mac(재설치·업데이트) — 다시 등록하지 않는다.
                let _ = self.store.clear_enrollment();
                (self.on_view)(EnrollView::Enrolled { alias: prov.target.alias.clone() });
                return;
            }
            attempt += 1;
            (self.on_view)(EnrollView::Searching { attempt });
            let on_view = self.on_view.clone();
            let view = move |v: EnrollView| on_view(v);
            let client = self.service.client();
            let mut last = Issue::MacUnreachable;
            let mut outcome = None;
            for (host, port) in lan_candidates(&self.service, &prov) {
                match lan_session(&client, &host, port, &prov, self.me.clone(), &view).await {
                    Outcome::Unavailable(issue) => {
                        if issue != Issue::MacUnreachable {
                            last = issue;
                        }
                    }
                    other => {
                        outcome = Some(other);
                        break;
                    }
                }
            }
            if outcome.is_none()
                && let Some(agent) = &self.remote
            {
                match remote_session(agent, &mut self.remote_statuses, &prov, &view).await {
                    Outcome::Unavailable(issue) => {
                        if last == Issue::MacUnreachable {
                            last = issue;
                        }
                    }
                    other => outcome = Some(other),
                }
            }
            match outcome {
                Some(Outcome::Done(peer, key, address)) => {
                    (self.on_done)(peer.clone(), key, address.clone());
                    // 같은 LAN이면 Mac에 이 PC의 수신 주소를 알린다(register) — Mac → Windows 첫 전송 후보. 실패해도 등록은 유효.
                    if let Some((host, port)) = address {
                        let _ = tokio::time::timeout(Duration::from_secs(5), self.service.add_device(&host, port)).await;
                    }
                    let _ = self.store.clear_enrollment();
                    (self.on_view)(EnrollView::Enrolled { alias: peer.alias });
                    return;
                }
                Some(Outcome::Final(issue)) => {
                    (self.on_view)(EnrollView::Failed { issue, retrying: false });
                    self.retry.notified().await;
                    attempt = 0;
                }
                _ => {
                    (self.on_view)(EnrollView::Failed { issue: last, retrying: true });
                    tokio::select! {
                        _ = tokio::time::sleep(backoff(attempt)) => {}
                        _ = self.retry.notified() => attempt = 0,
                    }
                }
            }
        }
    }
}

/// 화면·트레이 문구(Addendum §2.3·§3.4·§6.3). `connected`는 실제로 확인한 연결(LAN 탐색·원격 링크)일 때만 true.
/// 확인하지 못한 원인(전원 꺼짐·절전·차단 등)은 추측해서 쓰지 않는다.
pub fn message(view: &EnrollView, alias: &str, connected: bool) -> String {
    let issue_text = |issue: Issue| match issue {
        Issue::RemoteNotConfigured => "원격 경로가 설정되지 않아 같은 네트워크에서만 연결할 수 있습니다".to_string(),
        Issue::ServerAuthRequired => "원격 서버가 접근을 거부했습니다".to_string(),
        Issue::MacUnreachable | Issue::Unknown => format!("설치는 완료되었지만 {alias}에 연결할 수 없습니다."),
        Issue::ServiceUnavailable => format!("{alias}의 NotchBridge가 응답하지 않습니다."),
        Issue::TrustPending => format!("{alias}에서 승인을 기다리는 중입니다."),
        Issue::CertificateMismatch => format!("응답한 기기의 인증서가 {alias}와 달라 연결하지 않았습니다."),
        Issue::NetworkRestricted => "네트워크 정책으로 연결이 제한됩니다.".to_string(),
        Issue::Expired => "연결 파일의 등록 기간이 지났습니다 — Mac에서 '연결 파일 만들기…'로 새로 만드세요.".to_string(),
        Issue::Rejected => format!("{alias}에서 등록을 거부했습니다."),
        Issue::AlreadyUsed => "이 연결 파일은 이미 다른 PC가 사용했습니다.".to_string(),
        Issue::NotPending => format!("{alias}에 이 연결 파일의 등록 정보가 없습니다(취소됐거나 다른 Mac) — Mac에서 새로 만드세요."),
        Issue::WrongMac => format!("응답한 Mac이 지정된 {alias}가 아니어서 연결하지 않았습니다."),
    };
    match view {
        EnrollView::NotProvisioned => String::new(),
        EnrollView::Searching { .. } => format!("NotchBridge가 설치되었습니다. {alias}를 찾는 중…"),
        EnrollView::AwaitingMac { sas, .. } => format!("{alias}의 NotchManager에서 승인을 기다리는 중 — 확인 코드 {sas}"),
        EnrollView::Enrolled { .. } if connected => format!("{alias} — 연결됨"),
        EnrollView::Enrolled { .. } => format!("{alias}에 연결할 수 없습니다."),
        EnrollView::Failed { issue, retrying } => {
            let text = issue_text(*issue);
            if *retrying { format!("{text} 자동으로 다시 시도합니다.") } else { text }
        }
    }
}

/// 자동 재시도 간격: 10초부터 두 배씩, 최대 2분.
pub fn backoff(attempt: u32) -> Duration {
    Duration::from_secs((10u64 << attempt.saturating_sub(1).min(4)).min(120))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reasons_map_to_issues_and_finality() {
        assert_eq!(Issue::from_reason("provisioning expired"), Issue::Expired);
        assert_eq!(Issue::from_reason("rejected on the other device"), Issue::Rejected);
        assert_eq!(Issue::from_reason("enrollment already used by another device"), Issue::AlreadyUsed);
        assert_eq!(Issue::from_reason("peer is not the provisioned Mac"), Issue::WrongMac);
        assert_eq!(Issue::from_reason("weird"), Issue::Unknown);
        assert!(Issue::Expired.is_final() && !Issue::MacUnreachable.is_final() && !Issue::Unknown.is_final());
        assert_eq!(backoff(1), Duration::from_secs(10));
        assert_eq!(backoff(3), Duration::from_secs(40));
        assert_eq!(backoff(9), Duration::from_secs(120));
    }

    #[test]
    fn messages_follow_the_addendum_wording() {
        let alias = "MacBook Pro";
        assert_eq!(message(&EnrollView::Enrolled { alias: alias.into() }, alias, true), "MacBook Pro — 연결됨");
        assert_eq!(message(&EnrollView::Enrolled { alias: alias.into() }, alias, false), "MacBook Pro에 연결할 수 없습니다.");
        assert_eq!(
            message(&EnrollView::Failed { issue: Issue::MacUnreachable, retrying: false }, alias, false),
            "설치는 완료되었지만 MacBook Pro에 연결할 수 없습니다."
        );
        assert!(message(&EnrollView::Failed { issue: Issue::Unknown, retrying: true }, alias, false).ends_with("자동으로 다시 시도합니다."));
        assert!(message(&EnrollView::AwaitingMac { sas: "1234 5678".into(), via: "lan".into() }, alias, false).contains("1234 5678"));
        // 확인하지 못한 원인을 추측하지 않는다
        for v in [EnrollView::Failed { issue: Issue::Unknown, retrying: false }, EnrollView::Failed { issue: Issue::MacUnreachable, retrying: true }] {
            let m = message(&v, alias, false);
            assert!(!m.contains("꺼") && !m.contains("절전") && !m.contains("차단"), "{m}");
        }
    }
}
