//! TCP ⇄ WebRTC 다중화 터널.
//!
//! 링크마다 **DataChannel 하나**(`nb-mux`)를 offer 쪽이 offer 전에 만들고(링크가 끝날 때까지 닫지 않음), 그 위에
//! TCP 연결 여러 개를 연결 id로 다중화한다. 요청마다 채널을 열고 닫지 않는다 — webrtc 0.21에서 채널 개폐(DCEP)가
//! 이어질 때 ① 끝난 채널의 close가 새 채널을 닫거나 ② 연결 뒤 새로 연 채널의 개방 요청이 도착하지 않는 현상,
//! ③ 미리 합의한(negotiated) 채널은 상대가 채널을 붙이기 전 첫 데이터가 도착해 채널이 망가지는 현상을 재현했다
//! (전체 경로 시험 간헐 실패, `qa/v0.1.3_B1/LEDGER.md`). offer 전에 만든 in-band 채널은 받는 쪽이 association 성립 뒤에
//! 알리므로 이 경합이 없다.
//!
//! 프레임: `[종류 1바이트][연결 id 4바이트 BE][내용]` — OPEN(대상), DATA, FIN(반쪽 닫기), RST(중단).
//! 대상은 **상대 기기의 LocalSend 포트 하나뿐**이다(OPEN 내용 "localsend"만 받는다). 임의 포트·호스트 전달, 원격 명령,
//! 원격 탐색 통로가 되지 않는다. 연결 id는 offer 쪽이 홀수, answer 쪽이 짝수라 서로 겹치지 않는다.
//! 혼잡 제어: 채널 송신 버퍼 한도(`send`가 막힘)와 연결별 유한 큐가 TCP 읽기·쓰기까지 압력을 전달한다.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use bytes::{BufMut, Bytes, BytesMut};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, oneshot};
use webrtc::data_channel::{DataChannel, DataChannelEvent};

pub const MUX_LABEL: &str = "nb-mux";
/// DATA 프레임 하나에 싣는 TCP 바이트(헤더 5바이트 별도). 협상 최대 크기(64KiB)보다 작게.
pub const CHUNK: usize = 32 * 1024;
const TARGET: &[u8] = b"localsend";
const OPEN: u8 = 1;
const DATA: u8 = 2;
const FIN: u8 = 3;
const RST: u8 = 4;
const PER_CONN_QUEUE: usize = 64;

#[derive(Default)]
pub struct TunnelStats {
    pub opened: AtomicU64,
    pub active: AtomicU64,
    pub bytes_out: AtomicU64,
    pub bytes_in: AtomicU64,
}

/// 받은 프레임을 연결로 넘기는 손잡이. `None`은 상대의 FIN.
type ConnTx = mpsc::Sender<Option<Bytes>>;
type Conns = Arc<Mutex<HashMap<u32, ConnTx>>>;

/// 다중화 채널 하나(링크 하나). 버리면(drop) 모든 연결이 닫힌다.
pub struct Mux {
    out: mpsc::Sender<Bytes>,
    conns: Conns,
    next_id: AtomicU32,
    stats: Arc<TunnelStats>,
    tasks: Vec<tokio::task::JoinHandle<()>>,
}

impl Drop for Mux {
    fn drop(&mut self) {
        for t in &self.tasks {
            t.abort();
        }
        self.conns.lock().unwrap().clear();
    }
}

fn frame(kind: u8, id: u32, payload: &[u8]) -> Bytes {
    let mut b = BytesMut::with_capacity(5 + payload.len());
    b.put_u8(kind);
    b.put_u32(id);
    b.extend_from_slice(payload);
    b.freeze()
}

impl Mux {
    /// 채널이 열리면 `opened`로 알린다. `local_service`는 상대가 연 연결의 도착지(이 기기의 LocalSend 포트).
    pub fn start(dc: Arc<dyn DataChannel>, offerer: bool, local_service: SocketAddr, stats: Arc<TunnelStats>, opened: oneshot::Sender<()>) -> Self {
        let (out_tx, mut out_rx) = mpsc::channel::<Bytes>(PER_CONN_QUEUE);
        let conns: Conns = Arc::new(Mutex::new(HashMap::new()));
        // 송신: 프레임 순서를 그대로 지킨다(OPEN이 DATA보다 먼저).
        let send_dc = dc.clone();
        let sender = tokio::spawn(async move {
            while let Some(f) = out_rx.recv().await {
                if send_dc.send(BytesMut::from(&f[..])).await.is_err() {
                    break;
                }
            }
        });
        // 수신: 열림 알림 → 프레임 분배.
        let (recv_conns, recv_out, recv_stats) = (conns.clone(), out_tx.clone(), stats.clone());
        let receiver = tokio::spawn(async move {
            let mut opened = Some(opened);
            while let Some(event) = dc.poll().await {
                match event {
                    DataChannelEvent::OnOpen => {
                        if let Some(tx) = opened.take() {
                            let _ = tx.send(());
                        }
                    }
                    DataChannelEvent::OnMessage(msg) => {
                        let data = msg.data;
                        if data.len() < 5 {
                            continue;
                        }
                        let id = u32::from_be_bytes([data[1], data[2], data[3], data[4]]);
                        let payload = Bytes::copy_from_slice(&data[5..]);
                        dispatch(data[0], id, payload, &recv_conns, &recv_out, local_service, &recv_stats).await;
                    }
                    DataChannelEvent::OnClose | DataChannelEvent::OnError => break,
                    _ => {}
                }
            }
            recv_conns.lock().unwrap().clear(); // 채널이 끝나면 모든 연결을 닫는다
        });
        Self { out: out_tx, conns, next_id: AtomicU32::new(if offerer { 1 } else { 2 }), stats, tasks: vec![sender, receiver] }
    }

    /// 이 기기에서 들어온 TCP 연결을 상대 LocalSend 포트로 잇는다.
    pub fn open(&self, tcp: TcpStream) {
        let id = self.next_id.fetch_add(2, Ordering::Relaxed);
        let out = self.out.clone();
        let (tx, rx) = mpsc::channel(PER_CONN_QUEUE);
        self.conns.lock().unwrap().insert(id, tx);
        let (conns, stats) = (self.conns.clone(), self.stats.clone());
        tokio::spawn(async move {
            if out.send(frame(OPEN, id, TARGET)).await.is_err() {
                return;
            }
            run_conn(id, tcp, rx, out, conns, stats).await;
        });
    }
}

async fn dispatch(kind: u8, id: u32, payload: Bytes, conns: &Conns, out: &mpsc::Sender<Bytes>, local_service: SocketAddr, stats: &Arc<TunnelStats>) {
    match kind {
        OPEN => {
            if payload.as_ref() != TARGET || conns.lock().unwrap().contains_key(&id) {
                let _ = out.send(frame(RST, id, &[])).await; // 대상은 LocalSend 하나뿐
                return;
            }
            let (tx, rx) = mpsc::channel(PER_CONN_QUEUE);
            conns.lock().unwrap().insert(id, tx);
            let (conns, out, stats) = (conns.clone(), out.clone(), stats.clone());
            tokio::spawn(async move {
                match TcpStream::connect(local_service).await {
                    Ok(tcp) => run_conn(id, tcp, rx, out, conns, stats).await,
                    Err(e) => {
                        log::debug!("[remote] mux conn {id}: local service connect failed: {e}");
                        conns.lock().unwrap().remove(&id);
                        let _ = out.send(frame(RST, id, &[])).await;
                    }
                }
            });
        }
        DATA | FIN => {
            let tx = conns.lock().unwrap().get(&id).cloned();
            if let Some(tx) = tx {
                let _ = tx.send(if kind == DATA { Some(payload) } else { None }).await; // 쓰기가 밀리면 기다린다
            }
        }
        RST => {
            conns.lock().unwrap().remove(&id); // 손잡이를 버리면 쓰기 쪽이 끝나고 TCP가 닫힌다
        }
        _ => {}
    }
}

/// 연결 하나: TCP 읽기 → DATA/FIN, 받은 DATA/FIN → TCP 쓰기. 양쪽이 모두 끝나면 정리한다.
async fn run_conn(id: u32, tcp: TcpStream, mut from_peer: mpsc::Receiver<Option<Bytes>>, out: mpsc::Sender<Bytes>, conns: Conns, stats: Arc<TunnelStats>) {
    let _ = tcp.set_nodelay(true);
    stats.opened.fetch_add(1, Ordering::Relaxed);
    stats.active.fetch_add(1, Ordering::Relaxed);
    let (mut reader, mut writer) = tcp.into_split();
    let (up_out, up_stats) = (out.clone(), stats.clone());
    let mut upstream = tokio::spawn(async move {
        let mut buf = vec![0u8; CHUNK];
        loop {
            match reader.read(&mut buf).await {
                Ok(0) => return up_out.send(frame(FIN, id, &[])).await.is_ok(),
                Ok(n) => {
                    if up_out.send(frame(DATA, id, &buf[..n])).await.is_err() {
                        return false;
                    }
                    up_stats.bytes_out.fetch_add(n as u64, Ordering::Relaxed);
                }
                Err(_) => {
                    let _ = up_out.send(frame(RST, id, &[])).await;
                    return false;
                }
            }
        }
    });
    let mut clean = true;
    loop {
        match from_peer.recv().await {
            Some(Some(data)) => {
                if writer.write_all(&data).await.is_err() {
                    clean = false;
                    let _ = out.send(frame(RST, id, &[])).await;
                    break;
                }
                stats.bytes_in.fetch_add(data.len() as u64, Ordering::Relaxed);
            }
            Some(None) => {
                let _ = writer.shutdown().await; // 상대의 FIN — HTTP 요청·응답 경계를 지킨다
                break;
            }
            None => {
                clean = false; // RST 또는 채널 종료
                break;
            }
        }
    }
    if clean {
        // 상대는 다 보냈다 — 우리 쪽 송신(요청 본문·응답 꼬리)이 끝날 때까지 기다린다.
        let _ = tokio::time::timeout(std::time::Duration::from_secs(3600), &mut upstream).await;
    }
    upstream.abort();
    conns.lock().unwrap().remove(&id);
    stats.active.fetch_sub(1, Ordering::Relaxed);
    log::debug!("[remote] mux conn {id} end clean={clean}");
}
