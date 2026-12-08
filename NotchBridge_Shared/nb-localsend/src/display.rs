//! 화면 공유(v0.1.4 B1) — 이 PC의 모니터 하나(가상 모니터가 있으면 그것 = 확장 화면)를 태블릿에 보낸다.
//!
//! 방향은 Control Deck과 같다: 태블릿이 요청을 쌓고(`POST …/workspace/display`), 이 PC가 받아 가서 답(토큰)을 준 뒤
//! **이 PC가 태블릿의 서버에 연결을 하나 더 열어**(`POST …/workspace/host/display?token=…`, Upgrade: nb-display) 그 위로 화면 흐름을 보낸다.
//! 들어오는 연결은 받지 않는다. 연결은 서버 지문을 고정한 mTLS다(영상·입력 모두 암호화).
//!
//! 흐름의 규약은 Mac ↔ 태블릿과 같다(`contracts/display_stream.json`): 메시지 = 종류(1) + 길이(4, BE) + 본문.
//! 잡기·인코딩·입력 넣기는 플랫폼 코드([`DisplayHost`])가 한다 — 여기는 문지기와 길만 맡는다.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::service::Service;
use crate::Error;

pub const DISPLAY_PATH: &str = "/api/notchbridge/v1/workspace/display";
pub const HOST_DISPLAY_PATH: &str = "/api/notchbridge/v1/workspace/host/display";
pub const UPGRADE: &str = "nb-display";

pub const CONFIG: u8 = 1;
pub const VIDEO: u8 = 2;
pub const BYE: u8 = 3;
pub const PING: u8 = 4;
pub const INPUT: u8 = 16;
pub const KEYFRAME: u8 = 17;
pub const STATS: u8 = 18;
pub const HEADER: usize = 5;
pub const MAX_PAYLOAD: usize = 8 << 20;
pub const INPUT_LENGTH: usize = 14;
/// 화면이 그대로일 때 이만큼마다 PING을 보낸다(태블릿은 8초 조용하면 끊긴 것으로 본다).
pub const PING_INTERVAL: Duration = Duration::from_secs(2);

/// 태블릿이 알리는 자기 화면.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DisplayRequest {
    pub width_pixels: u32,
    pub height_pixels: u32,
    pub refresh_rate: f64,
    pub density_dpi: u32,
    #[serde(default)]
    pub codecs: Vec<String>,
    /// "extend"(가상 모니터) · "mirror"(주 모니터를 그대로) — v0.1.4 B2. 없으면 호스트가 정한다(가상 모니터가 있으면 확장).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<String>,
}

/// 이 PC가 정한 화면. 시작 응답에는 토큰이 붙고, CONFIG 메시지에는 없다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DisplayOffer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub token: Option<String>,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub codec: String,
    pub scale: u32,
    /// true면 확장 화면(가상 모니터), false면 있는 모니터를 그대로 비춘다.
    #[serde(default)]
    pub extended: bool,
}

pub fn encode(kind: u8, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(HEADER + payload.len());
    out.push(kind);
    out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    out.extend_from_slice(payload);
    out
}

/// VIDEO 메시지 하나: 플래그(비트 0 키프레임 · 1 매개변수 집합) + 표시 시각(µs) + Annex-B.
pub fn encode_video(keyframe: bool, parameter_sets: bool, micros: u64, annex_b: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(HEADER + 9 + annex_b.len());
    out.push(VIDEO);
    out.extend_from_slice(&((9 + annex_b.len()) as u32).to_be_bytes());
    out.push(u8::from(keyframe) | (u8::from(parameter_sets) << 1));
    out.extend_from_slice(&micros.to_be_bytes());
    out.extend_from_slice(annex_b);
    out
}

/// 흐름의 바이트(임의의 조각)를 메시지로 자른다.
#[derive(Default)]
pub struct Parser {
    buffer: Vec<u8>,
}

impl Parser {
    /// 다 모인 메시지들. 길이가 상한을 넘으면 Err(규약 위반 — 끊는다).
    pub fn append(&mut self, data: &[u8]) -> Result<Vec<(u8, Vec<u8>)>, ()> {
        self.buffer.extend_from_slice(data);
        let mut out = Vec::new();
        let mut at = 0;
        while self.buffer.len() - at >= HEADER {
            let length = u32::from_be_bytes([self.buffer[at + 1], self.buffer[at + 2], self.buffer[at + 3], self.buffer[at + 4]]) as usize;
            if length > MAX_PAYLOAD {
                return Err(());
            }
            if self.buffer.len() - at < HEADER + length {
                break;
            }
            out.push((self.buffer[at], self.buffer[at + HEADER..at + HEADER + length].to_vec()));
            at += HEADER + length;
        }
        self.buffer.drain(..at);
        Ok(out)
    }
}

pub const ACTION_DOWN: u8 = 0;
pub const ACTION_MOVE: u8 = 1;
pub const ACTION_UP: u8 = 2;
pub const ACTION_CANCEL: u8 = 3;
pub const ACTION_HOVER: u8 = 4;
pub const ACTION_SCROLL: u8 = 5;

/// 입력 하나(14바이트). 좌표·필압은 0…65535.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DisplayInput {
    pub action: u8,
    pub tool: u8,
    pub pointer: u8,
    pub buttons: u8,
    pub x: u16,
    pub y: u16,
    pub pressure: u16,
    pub delta_x: i16,
    pub delta_y: i16,
}

impl DisplayInput {
    pub fn decode(p: &[u8]) -> Option<Self> {
        if p.len() != INPUT_LENGTH || p[0] > ACTION_SCROLL || p[1] > 3 {
            return None;
        }
        let u = |i: usize| u16::from_be_bytes([p[i], p[i + 1]]);
        Some(Self { action: p[0], tool: p[1], pointer: p[2], buttons: p[3], x: u(4), y: u(6), pressure: u(8), delta_x: u(10) as i16, delta_y: u(12) as i16 })
    }
    pub fn encode(&self) -> [u8; INPUT_LENGTH] {
        let mut out = [0u8; INPUT_LENGTH];
        out[..4].copy_from_slice(&[self.action, self.tool, self.pointer, self.buttons]);
        for (i, v) in [(4, self.x), (6, self.y), (8, self.pressure), (10, self.delta_x as u16), (12, self.delta_y as u16)] {
            out[i..i + 2].copy_from_slice(&v.to_be_bytes());
        }
        out
    }
}

/// 태블릿에서 온 것.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DisplayEvent {
    Input(DisplayInput),
    /// 키프레임을 다시 달라(디코더를 새로 만들었다).
    Keyframe,
}

/// 플랫폼 코드가 흐름을 쓰고 읽는 손잡이(막는 스레드에서 쓴다).
pub struct DisplayIo {
    tx: tokio::sync::mpsc::Sender<Vec<u8>>,
    rx: std::sync::mpsc::Receiver<DisplayEvent>,
    stop: Arc<AtomicBool>,
}

impl DisplayIo {
    /// 끝내야 하는가(태블릿이 끊었다 · 사용자가 껐다 · 다른 요청이 대신했다).
    pub fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
    }
    /// 보낼 것이 밀려 있다 — 새 프레임을 만들지 말고 건너뛴다(인코딩한 프레임은 버릴 수 없다).
    pub fn congested(&self) -> bool {
        self.tx.capacity() == 0
    }
    /// 메시지 하나(이미 [`encode`]한 바이트)를 보낸다. 흐름이 끝났으면 false.
    pub fn send(&self, message: Vec<u8>) -> bool {
        !self.stopped() && self.tx.blocking_send(message).is_ok()
    }
    pub fn poll(&self) -> Option<DisplayEvent> {
        self.rx.try_recv().ok()
    }
}

/// 플랫폼의 화면 잡기·인코딩·입력 넣기.
pub trait DisplayHost: Send + Sync {
    /// 이 PC에서 화면을 보낼 수 있는가.
    fn available(&self) -> bool;
    /// 보낼 모니터와 크기를 정한다(토큰 없이). 못 하면 사용자에게 보일 이유.
    fn prepare(&self, request: &DisplayRequest) -> Result<DisplayOffer, String>;
    /// 흐름 하나를 끝까지 돈다(막는다). CONFIG는 이미 나갔다. 돌려주는 것은 끝난 이유(태블릿에 BYE로 간다).
    fn run(&self, offer: &DisplayOffer, io: &DisplayIo) -> String;
}

struct Active {
    fingerprint: String,
    token: String,
    offer: DisplayOffer,
    stop: Arc<AtomicBool>,
    /// 아직 연결을 열지 않았다(답을 보낸 뒤 연다).
    started: bool,
}

/// 화면 공유의 상태(메모리) — 한 번에 한 기기.
#[derive(Default)]
pub struct Displays {
    host: Mutex<Option<Arc<dyn DisplayHost>>>,
    active: Mutex<Option<Active>>,
}

/// 시작 요청의 결과.
pub enum StartOutcome {
    Offer(DisplayOffer),
    Unavailable,
    Busy,
    Failed(String),
}

impl Displays {
    pub fn set_host(&self, host: Option<Arc<dyn DisplayHost>>) {
        *self.host.lock().unwrap() = host;
    }
    pub fn host(&self) -> Option<Arc<dyn DisplayHost>> {
        self.host.lock().unwrap().clone()
    }
    pub fn available(&self) -> bool {
        self.host().is_some_and(|h| h.available())
    }
    /// 지금 화면을 받는 기기(지문).
    pub fn active_fingerprint(&self) -> Option<String> {
        self.active.lock().unwrap().as_ref().map(|a| a.fingerprint.clone())
    }

    /// 그 기기의 화면을 준비한다. 같은 기기가 다시 요청하면 이전 흐름을 끝내고 새로 준다. 다른 기기가 쓰는 중이면 Busy.
    pub fn start(&self, fingerprint: &str, request: &DisplayRequest) -> StartOutcome {
        let Some(host) = self.host().filter(|h| h.available()) else { return StartOutcome::Unavailable };
        {
            let mut active = self.active.lock().unwrap();
            match active.as_ref() {
                Some(a) if a.fingerprint != fingerprint => return StartOutcome::Busy,
                Some(a) => {
                    a.stop.store(true, Ordering::Relaxed);
                    *active = None;
                }
                None => {}
            }
        }
        let mut offer = match host.prepare(request) {
            Ok(o) => o,
            Err(reason) => return StartOutcome::Failed(reason),
        };
        let token = hex::encode(rand::random::<[u8; 16]>());
        offer.token = None;
        *self.active.lock().unwrap() = Some(Active { fingerprint: fingerprint.to_string(), token: token.clone(), offer: offer.clone(), stop: Arc::default(), started: false });
        offer.token = Some(token);
        StartOutcome::Offer(offer)
    }

    /// 그 기기의 화면을 끝낸다(없으면 아무 일도 없다).
    pub fn stop(&self, fingerprint: Option<&str>) {
        let mut active = self.active.lock().unwrap();
        if active.as_ref().is_some_and(|a| fingerprint.is_none_or(|fp| a.fingerprint == fp)) {
            if let Some(a) = active.take() {
                a.stop.store(true, Ordering::Relaxed);
            }
        }
    }

    /// 답을 보낸 뒤: 아직 열지 않은 흐름이 있으면 한 번만 꺼내 준다.
    fn take_start(&self, fingerprint: &str) -> Option<(String, DisplayOffer, Arc<AtomicBool>)> {
        let mut active = self.active.lock().unwrap();
        let a = active.as_mut().filter(|a| a.fingerprint == fingerprint && !a.started)?;
        a.started = true;
        Some((a.token.clone(), a.offer.clone(), a.stop.clone()))
    }

    fn finish(&self, token: &str) {
        let mut active = self.active.lock().unwrap();
        if active.as_ref().is_some_and(|a| a.token == token) {
            *active = None;
        }
    }
}

impl Service {
    pub fn displays(&self) -> &Displays {
        &self.inner.workspace.displays
    }

    /// 화면 공유를 끈다(사용자가 이 PC에서 · 허용을 껐을 때).
    pub fn stop_display(&self, fingerprint: Option<&str>) {
        self.displays().stop(fingerprint);
        self.inner.publish();
    }

    /// 요청에 답한 뒤 부른다 — 그 기기에 열 화면 흐름이 생겼으면 연결을 열고 끝까지 돈다(따로 도는 작업).
    pub fn spawn_display_stream(&self, host: &str, port: u16, fingerprint: &str) {
        let fp = fingerprint.to_ascii_uppercase();
        let Some((token, offer, stop)) = self.displays().take_start(&fp) else { return };
        let Some(platform) = self.displays().host() else { return };
        let (service, host) = (self.clone(), host.to_string());
        self.inner.publish();
        tokio::spawn(async move {
            let reason = service.display_stream(&host, port, &fp, &token, &offer, stop.clone(), platform).await;
            log::info!("[NotchBridge] display stream ended: {}", reason.as_deref().unwrap_or("closed"));
            stop.store(true, Ordering::Relaxed);
            service.displays().finish(&token);
            service.inner.publish();
        });
    }

    #[allow(clippy::too_many_arguments)]
    async fn display_stream(&self, host: &str, port: u16, fp: &str, token: &str, offer: &DisplayOffer, stop: Arc<AtomicBool>, platform: Arc<dyn DisplayHost>) -> Option<String> {
        // 태블릿은 답을 받은 뒤에 자리를 건다 — 조금 이르면 409다. 잠깐 다시 해 본다.
        let path = format!("{HOST_DISPLAY_PATH}?token={token}");
        let started = Instant::now();
        let stream = loop {
            if stop.load(Ordering::Relaxed) {
                return Some("stopped before connecting".into());
            }
            match self.client().upgrade(host, port, fp, &path, UPGRADE).await {
                Ok(s) => break s,
                Err(Error::Rejected { status: 409, .. }) if started.elapsed() < Duration::from_secs(8) => tokio::time::sleep(Duration::from_millis(150)).await,
                Err(e) => return Some(format!("connect failed: {e}")),
            }
        };
        let (mut reader, mut writer) = tokio::io::split(stream);
        let (tx, mut out_rx) = tokio::sync::mpsc::channel::<Vec<u8>>(4);
        let (event_tx, event_rx) = std::sync::mpsc::channel::<DisplayEvent>();
        let config = serde_json::to_vec(offer).unwrap_or_default();
        if tx.send(encode(CONFIG, &config)).await.is_err() {
            return None;
        }
        let write_stop = stop.clone();
        let write = tokio::spawn(async move {
            while let Some(message) = out_rx.recv().await {
                // 태블릿이 받지 않으면(멈춤) 오래 붙잡지 않는다.
                match tokio::time::timeout(Duration::from_secs(10), writer.write_all(&message)).await {
                    Ok(Ok(())) => {}
                    _ => {
                        write_stop.store(true, Ordering::Relaxed);
                        break;
                    }
                }
                if out_rx.is_empty() && writer.flush().await.is_err() {
                    write_stop.store(true, Ordering::Relaxed);
                    break;
                }
            }
            let _ = writer.shutdown().await;
        });
        let read_stop = stop.clone();
        let read = tokio::spawn(async move {
            let mut parser = Parser::default();
            let mut buffer = vec![0u8; 16 * 1024];
            loop {
                let n = match reader.read(&mut buffer).await {
                    Ok(n) if n > 0 => n,
                    _ => break,
                };
                let Ok(messages) = parser.append(&buffer[..n]) else { break };
                for (kind, payload) in messages {
                    let event = match kind {
                        INPUT => DisplayInput::decode(&payload).map(DisplayEvent::Input),
                        KEYFRAME => Some(DisplayEvent::Keyframe),
                        _ => None,
                    };
                    if let Some(e) = event {
                        let _ = event_tx.send(e);
                    }
                }
            }
            read_stop.store(true, Ordering::Relaxed);
        });
        let io = DisplayIo { tx: tx.clone(), rx: event_rx, stop: stop.clone() };
        let run_offer = offer.clone();
        let reason = tokio::task::spawn_blocking(move || platform.run(&run_offer, &io)).await.unwrap_or_else(|_| "display host crashed".into());
        // 이유를 알리고 닫는다(연결이 살아 있을 때만 간다).
        let bye = serde_json::json!({ "reason": reason }).to_string();
        let _ = tokio::time::timeout(Duration::from_secs(2), tx.send(encode(BYE, bye.as_bytes()))).await;
        drop(tx);
        let _ = tokio::time::timeout(Duration::from_secs(3), write).await;
        read.abort();
        Some(reason)
    }
}

// ── 영상 바이트를 다루는 순수 함수(플랫폼 코드가 쓴다 — 어디서나 시험한다) ─────────────

/// Annex-B 안의 NAL 종류들(H.264: 머리 바이트의 아래 5비트).
pub fn h264_nal_types(annex_b: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut i = 0;
    while i + 3 < annex_b.len() {
        if annex_b[i] == 0 && annex_b[i + 1] == 0 && (annex_b[i + 2] == 1 || (annex_b[i + 2] == 0 && annex_b[i + 3] == 1)) {
            let at = if annex_b[i + 2] == 1 { i + 3 } else { i + 4 };
            if at < annex_b.len() {
                out.push(annex_b[at] & 0x1F);
            }
            i = at;
        } else {
            i += 1;
        }
    }
    out
}

/// BGRA(위에서 아래로, `stride` 바이트마다 한 줄) → NV12(BT.709, 좁은 범위). `width`·`height`는 짝수.
pub fn bgra_to_nv12(bgra: &[u8], stride: usize, width: usize, height: usize, out: &mut [u8]) {
    debug_assert!(width % 2 == 0 && height % 2 == 0 && out.len() >= width * height * 3 / 2);
    let (luma, chroma) = out.split_at_mut(width * height);
    for y in 0..height {
        let row = &bgra[y * stride..y * stride + width * 4];
        let dst = &mut luma[y * width..(y + 1) * width];
        for (x, px) in row.chunks_exact(4).enumerate() {
            let (b, g, r) = (px[0] as i32, px[1] as i32, px[2] as i32);
            dst[x] = ((47 * r + 157 * g + 16 * b + 128) >> 8) as u8 + 16;
        }
    }
    for y in (0..height).step_by(2) {
        let (top, bottom) = (&bgra[y * stride..y * stride + width * 4], &bgra[(y + 1) * stride..(y + 1) * stride + width * 4]);
        let dst = &mut chroma[(y / 2) * width..(y / 2 + 1) * width];
        for x in (0..width).step_by(2) {
            let i = x * 4;
            let b = (top[i] as i32 + top[i + 4] as i32 + bottom[i] as i32 + bottom[i + 4] as i32 + 2) >> 2;
            let g = (top[i + 1] as i32 + top[i + 5] as i32 + bottom[i + 1] as i32 + bottom[i + 5] as i32 + 2) >> 2;
            let r = (top[i + 2] as i32 + top[i + 6] as i32 + bottom[i + 2] as i32 + bottom[i + 6] as i32 + 2) >> 2;
            dst[x] = (((-26 * r - 86 * g + 112 * b + 128) >> 8) + 128).clamp(0, 255) as u8;
            dst[x + 1] = (((112 * r - 102 * g - 10 * b + 128) >> 8) + 128).clamp(0, 255) as u8;
        }
    }
}

/// 비트레이트(bps): 화소 수와 프레임 수에 맞추되 4~24Mbps 안에서.
pub fn bitrate_for(width: u32, height: u32, fps: u32) -> u32 {
    let raw = (width as u64 * height as u64 * fps as u64) / 10;
    raw.clamp(4_000_000, 24_000_000) as u32
}

/// 0…65535 좌표를 모니터 안의 픽셀 자리로(왼쪽 위 기준).
pub fn to_pixel(normalized: u16, size: i32) -> i32 {
    if size <= 1 {
        return 0;
    }
    ((normalized as i64 * (size as i64 - 1) + 32767) / 65535) as i32
}

#[cfg(test)]
mod tests {
    use super::*;

    fn contract() -> serde_json::Value {
        serde_json::from_str(include_str!("../../contracts/display_stream.json")).unwrap()
    }

    #[test]
    fn messages_and_inputs_match_the_shared_contract() {
        let c = contract();
        for (name, kind) in [("config", CONFIG), ("video", VIDEO), ("bye", BYE), ("ping", PING), ("input", INPUT), ("keyframe", KEYFRAME), ("stats", STATS)] {
            assert_eq!(c["types"][name], kind, "{name}");
        }
        assert_eq!(c["maxPayload"], MAX_PAYLOAD);
        for m in c["messages"].as_array().unwrap() {
            let bytes = hex::decode(m["hex"].as_str().unwrap()).unwrap();
            let payload = hex::decode(m["payloadHex"].as_str().unwrap()).unwrap();
            assert_eq!(encode(m["type"].as_u64().unwrap() as u8, &payload), bytes, "{m}");
            if let Some(data) = m["dataHex"].as_str() {
                let again = encode_video(m["keyframe"].as_bool().unwrap(), m["hasParameterSets"].as_bool().unwrap(), m["presentationMicros"].as_u64().unwrap(), &hex::decode(data).unwrap());
                assert_eq!(again, bytes);
            }
        }
        for i in c["inputs"].as_array().unwrap() {
            let bytes = hex::decode(i["hex"].as_str().unwrap()).unwrap();
            let n = |k: &str| i[k].as_i64().unwrap();
            let expected = DisplayInput {
                action: n("action") as u8,
                tool: n("tool") as u8,
                pointer: n("pointer") as u8,
                buttons: n("buttons") as u8,
                x: n("x") as u16,
                y: n("y") as u16,
                pressure: n("pressure") as u16,
                delta_x: n("deltaX") as i16,
                delta_y: n("deltaY") as i16,
            };
            assert_eq!(DisplayInput::decode(&bytes), Some(expected), "{i}");
            assert_eq!(expected.encode().to_vec(), bytes);
        }
        assert_eq!(DisplayInput::decode(&[0u8; 13]), None);
        assert_eq!(DisplayInput::decode(&[6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), None, "unknown action");
    }

    #[test]
    fn the_parser_cuts_messages_from_any_chunking_and_refuses_oversized_ones() {
        let stream: Vec<u8> = [encode(INPUT, &[1; 14]), encode(KEYFRAME, &[]), encode(STATS, b"{}")].concat();
        for chunk in [1, 2, 5, 7, stream.len()] {
            let mut parser = Parser::default();
            let mut got = Vec::new();
            for piece in stream.chunks(chunk) {
                got.extend(parser.append(piece).unwrap());
            }
            assert_eq!(got, vec![(INPUT, vec![1; 14]), (KEYFRAME, vec![]), (STATS, b"{}".to_vec())], "chunk {chunk}");
        }
        let mut big = vec![VIDEO];
        big.extend_from_slice(&((MAX_PAYLOAD as u32) + 1).to_be_bytes());
        assert!(Parser::default().append(&big).is_err());
    }

    #[test]
    fn video_helpers_read_nal_types_and_convert_colours() {
        assert_eq!(h264_nal_types(&[0, 0, 0, 1, 0x67, 9, 0, 0, 1, 0x68, 0, 0, 0, 1, 0x65, 1, 2]), vec![7, 8, 5]);
        assert_eq!(h264_nal_types(&[0, 0, 0, 1, 0x41, 0]), vec![1]);
        assert!(h264_nal_types(&[1, 2, 3]).is_empty());
        // 2x2 한 가지 색 → Y 넷 + UV 한 쌍(BT.709 좁은 범위).
        let convert = |b: u8, g: u8, r: u8| {
            let mut out = [0u8; 6];
            bgra_to_nv12(&[b, g, r, 255].repeat(4), 8, 2, 2, &mut out);
            out
        };
        assert_eq!(convert(255, 255, 255), [235, 235, 235, 235, 128, 128]);
        assert_eq!(convert(0, 0, 0), [16, 16, 16, 16, 128, 128]);
        let red = convert(0, 0, 255);
        assert!((red[0] as i32 - 63).abs() <= 1 && (red[4] as i32 - 102).abs() <= 1 && (red[5] as i32 - 240).abs() <= 1, "{red:?}");
        // 줄 끝의 채움 바이트(stride > width*4)는 읽지 않는다.
        let mut padded = Vec::new();
        for _ in 0..2 {
            padded.extend_from_slice(&[255, 255, 255, 255, 255, 255, 255, 255, 7, 7, 7, 7]);
        }
        let mut out = [0u8; 6];
        bgra_to_nv12(&padded, 12, 2, 2, &mut out);
        assert_eq!(out, [235, 235, 235, 235, 128, 128]);
        assert_eq!(bitrate_for(1920, 1080, 30), 6_220_800);
        assert_eq!(bitrate_for(640, 480, 30), 4_000_000);
        assert_eq!(bitrate_for(4096, 2304, 60), 24_000_000);
        assert_eq!((to_pixel(0, 1920), to_pixel(65535, 1920), to_pixel(32768, 1921)), (0, 1919, 960));
    }

    struct Fake(bool);
    impl DisplayHost for Fake {
        fn available(&self) -> bool {
            self.0
        }
        fn prepare(&self, request: &DisplayRequest) -> Result<DisplayOffer, String> {
            if request.width_pixels == 0 {
                return Err("no screen".into());
            }
            Ok(DisplayOffer { token: Some("leaked".into()), width: 1920, height: 1080, fps: 30, codec: "h264".into(), scale: 1, extended: true })
        }
        fn run(&self, _offer: &DisplayOffer, _io: &DisplayIo) -> String {
            "stopped".into()
        }
    }

    #[test]
    fn one_device_at_a_time_and_a_fresh_token_for_every_start() {
        let displays = Displays::default();
        let request = DisplayRequest { width_pixels: 2800, height_pixels: 1752, refresh_rate: 120.0, density_dpi: 266, codecs: vec!["h264".into()], mode: None };
        assert!(matches!(displays.start("AA", &request), StartOutcome::Unavailable));
        displays.set_host(Some(Arc::new(Fake(false))));
        assert!(matches!(displays.start("AA", &request), StartOutcome::Unavailable));
        displays.set_host(Some(Arc::new(Fake(true))));
        assert!(matches!(displays.start("AA", &DisplayRequest { width_pixels: 0, ..request.clone() }), StartOutcome::Failed(_)));
        assert_eq!(displays.active_fingerprint(), None);
        let StartOutcome::Offer(first) = displays.start("AA", &request) else { panic!() };
        let token = first.token.clone().unwrap();
        assert!(token.len() == 32 && token != "leaked", "the engine makes the token");
        assert!(matches!(displays.start("BB", &request), StartOutcome::Busy));
        // 흐름은 한 번만 꺼낸다. CONFIG에 실릴 조건에는 토큰이 없다.
        let (taken, offer, stop) = displays.take_start("AA").unwrap();
        assert_eq!((taken.as_str(), offer.token), (token.as_str(), None));
        assert!(displays.take_start("AA").is_none());
        // 같은 기기가 다시 요청하면 이전 흐름을 멈추고 새 토큰을 준다.
        let StartOutcome::Offer(second) = displays.start("AA", &request) else { panic!() };
        assert!(stop.load(Ordering::Relaxed) && second.token.as_deref() != Some(token.as_str()));
        // 다른 기기의 끝내기는 건드리지 못한다. 끝난 옛 흐름의 정리도 새 흐름을 지우지 않는다.
        displays.stop(Some("BB"));
        displays.finish(&token);
        assert_eq!(displays.active_fingerprint().as_deref(), Some("AA"));
        displays.stop(Some("AA"));
        assert_eq!(displays.active_fingerprint(), None);
    }
}
