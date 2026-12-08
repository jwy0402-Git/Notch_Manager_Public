//! USB 직접 연결(v0.1.4 B1, Windows A안) — 케이블 위의 바이트 통로에 기존 전송을 그대로 싣는 다중화 계층.
//! Mac(Swift `BridgeUSBLink.swift`)·Android(Kotlin `core/usb/UsbLink.kt`)와 같은 틀이다: 계약 `contracts/usb_link_frames.json`.
//!
//! - 이쪽 루프백에 "문"(TCP 리스너)을 연다. 엔진이 그 문으로 접속하면 통로 건너편의 엔진 서버로 이어진다.
//! - 엔진은 평소대로 mTLS로 말한다(지문 고정). 이 계층은 바이트만 나른다 — HELLO의 지문·이름은 힌트일 뿐이다.
//! - 흐름 번호: 호스트(PC)는 홀수, 액세서리(Galaxy)는 짝수. 흐름마다 받는 쪽이 허락한 만큼만 보낸다(WINDOW).
//! - 서비스 흐름(본문 있는 OPEN)은 받지 않는다(RESET) — 화면도 엔진 흐름(문)으로 간다.
//! - 통로에는 "연결"이 없다: 다중화기를 올리기 전에 SYNC/ACK로 자리를 맞추고, 틀이 깨지면 같은 통로에서 다시 맞춘다.

use std::collections::{HashMap, VecDeque};
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

use serde::{Deserialize, Serialize};

pub const PREFACE: &[u8] = b"NBUSB1\n";
pub const MAX_PAYLOAD: usize = 16384;
pub const INITIAL_WINDOW: i64 = 262_144;
pub const HEADER: usize = 9;
pub const SYNC: &[u8] = b"NBSYNC1\n";
pub const ACK: &[u8] = b"NBSACK1\n";
pub const NONCE: usize = 16;

pub const HELLO: u8 = 1;
pub const OPEN: u8 = 2;
pub const DATA: u8 = 3;
pub const CLOSE: u8 = 4;
pub const RESET: u8 = 5;
pub const PING: u8 = 6;
pub const PONG: u8 = 7;
pub const WINDOW: u8 = 8;

const BULK_LANE_LIMIT: usize = 256;

/// 케이블 통로 하나. 읽기와 쓰기는 서로 다른 스레드에서 동시에 불린다. `close` 뒤에는 걸려 있던 읽기가 오류로 돌아와야 한다.
pub trait Channel: Send + Sync + 'static {
    fn read(&self, buf: &mut [u8]) -> io::Result<usize>;
    fn write_all(&self, data: &[u8]) -> io::Result<()>;
    fn close(&self);
}

/// 건너편이 알린 자기소개(힌트 — 인증 근거가 아니다).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Hello {
    #[serde(default = "one")]
    pub version: u32,
    pub fingerprint: String,
    pub alias: String,
    pub platform: String,
    #[serde(rename = "serverPort")]
    pub server_port: u16,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub services: Option<Vec<String>>,
}

fn one() -> u32 {
    1
}

pub fn encode(kind: u8, stream: u32, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(HEADER + payload.len());
    out.push(kind);
    out.extend_from_slice(&stream.to_be_bytes());
    out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    out.extend_from_slice(payload);
    out
}

fn find(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack.windows(needle.len()).position(|w| w == needle)
}

/// 통로를 맞춘다. 돌려주는 값: ACK 바로 뒤에 이미 읽힌 새 연결의 바이트.
pub fn sync(channel: &dyn Channel, nonce: &[u8; NONCE]) -> io::Result<Vec<u8>> {
    let mut buffer: Vec<u8> = Vec::new();
    let mut last_peer: Option<Vec<u8>> = None;
    let mut chunk = vec![0u8; 16384];
    let mine = [SYNC, nonce].concat();
    channel.write_all(&mine)?;
    loop {
        loop {
            let (s, a) = (find(&buffer, SYNC), find(&buffer, ACK));
            let Some(at) = [s, a].into_iter().flatten().min() else {
                if buffer.len() >= SYNC.len() {
                    buffer.drain(..buffer.len() - (SYNC.len() - 1));
                }
                break;
            };
            let end = at + SYNC.len() + NONCE;
            if buffer.len() < end {
                buffer.drain(..at);
                break;
            }
            let value = buffer[at + SYNC.len()..end].to_vec();
            buffer.drain(..end);
            if Some(at) == s {
                if last_peer.as_deref() != Some(&value) {
                    channel.write_all(&mine)?;
                    channel.write_all(&[ACK, &value].concat())?;
                    last_peer = Some(value);
                }
            } else if value == nonce {
                return Ok(buffer);
            }
        }
        let n = channel.read(&mut chunk)?;
        if n == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        buffer.extend_from_slice(&chunk[..n]);
    }
}

/// 틀을 하나씩 읽는다(먼저 읽힌 바이트부터).
struct Reader<'a> {
    channel: &'a dyn Channel,
    buffer: Vec<u8>,
    chunk: Vec<u8>,
}

/// 읽기가 끝난 까닭.
enum ReadEnd {
    /// 통로가 죽었다(케이블 분리).
    Dead(io::Error),
    /// 틀이 깨졌다 — 같은 통로에서 다시 맞춘다.
    Garbled(String),
}

impl Reader<'_> {
    fn take(&mut self, count: usize) -> Result<Vec<u8>, ReadEnd> {
        while self.buffer.len() < count {
            let n = self.channel.read(&mut self.chunk).map_err(ReadEnd::Dead)?;
            if n == 0 {
                return Err(ReadEnd::Dead(io::ErrorKind::UnexpectedEof.into()));
            }
            self.buffer.extend_from_slice(&self.chunk[..n]);
        }
        Ok(self.buffer.drain(..count).collect())
    }

    fn frame(&mut self) -> Result<(u8, u32, Vec<u8>), ReadEnd> {
        let h = self.take(HEADER)?;
        let kind = h[0];
        if !(HELLO..=WINDOW).contains(&kind) {
            return Err(ReadEnd::Garbled(format!("bad frame type {kind}")));
        }
        let length = u32::from_be_bytes([h[5], h[6], h[7], h[8]]) as usize;
        if length > MAX_PAYLOAD {
            return Err(ReadEnd::Garbled(format!("bad frame length {length}")));
        }
        let stream = u32::from_be_bytes([h[1], h[2], h[3], h[4]]);
        Ok((kind, stream, if length > 0 { self.take(length)? } else { Vec::new() }))
    }
}

struct Stream {
    id: u32,
    socket: TcpStream,
    credit: Mutex<(i64, i64)>, // (보낼 수 있는 양, 받아서 아직 되돌려 주지 않은 양)
    wake: Condvar,
    gone: AtomicBool,
}

#[derive(Default)]
struct Lanes {
    control: VecDeque<Vec<u8>>,
    bulk: VecDeque<Vec<u8>>,
}

struct Mux {
    channel: Arc<dyn Channel>,
    host: bool,
    closed: AtomicBool,
    /// 쓰다가 통로가 죽었다.
    dead: AtomicBool,
    lanes: Mutex<Lanes>,
    lane_wake: Condvar,
    streams: Mutex<HashMap<u32, Arc<Stream>>>,
    next_stream: AtomicU32,
}

impl Mux {
    fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }

    fn close(&self) {
        if self.closed.swap(true, Ordering::SeqCst) {
            return;
        }
        for (_, s) in self.streams.lock().unwrap().drain() {
            s.gone.store(true, Ordering::SeqCst);
            let _ = s.socket.shutdown(Shutdown::Both);
            s.wake.notify_all();
        }
        self.lane_wake.notify_all();
    }

    /// 링크 제어는 앞 차선, 흐름의 데이터·CLOSE는 뒤 차선(같은 흐름의 순서를 지킨다). 뒤 차선만 길이를 막는다.
    fn send(&self, bytes: Vec<u8>) {
        let bulk = bytes.len() >= HEADER && bytes != PREFACE && (bytes[0] == DATA || bytes[0] == CLOSE);
        let mut lanes = self.lanes.lock().unwrap();
        while bulk && lanes.bulk.len() >= BULK_LANE_LIMIT && !self.is_closed() {
            lanes = self.lane_wake.wait_timeout(lanes, Duration::from_millis(500)).unwrap().0;
        }
        if self.is_closed() {
            return;
        }
        if bulk { lanes.bulk.push_back(bytes) } else { lanes.control.push_back(bytes) }
        self.lane_wake.notify_all();
    }

    fn write_loop(&self) {
        loop {
            let item = {
                let mut lanes = self.lanes.lock().unwrap();
                loop {
                    if self.is_closed() {
                        return;
                    }
                    if let Some(next) = lanes.control.pop_front().or_else(|| lanes.bulk.pop_front()) {
                        self.lane_wake.notify_all();
                        break next;
                    }
                    lanes = self.lane_wake.wait_timeout(lanes, Duration::from_millis(500)).unwrap().0;
                }
            };
            if self.channel.write_all(&item).is_err() {
                self.dead.store(true, Ordering::SeqCst);
                self.close();
                // 걸려 있는 읽기를 깨운다.
                self.channel.close();
                return;
            }
        }
    }

    fn drop_stream(&self, id: u32, notify: bool) {
        let Some(s) = self.streams.lock().unwrap().remove(&id) else { return };
        s.gone.store(true, Ordering::SeqCst);
        let _ = s.socket.shutdown(Shutdown::Both);
        s.wake.notify_all();
        if notify {
            self.send(encode(RESET, id, &[]));
        }
    }

    fn add(self: &Arc<Self>, id: u32, socket: TcpStream) {
        let _ = socket.set_nodelay(true);
        let stream = Arc::new(Stream { id, socket, credit: Mutex::new((INITIAL_WINDOW, 0)), wake: Condvar::new(), gone: AtomicBool::new(false) });
        self.streams.lock().unwrap().insert(id, stream.clone());
        let mux = self.clone();
        std::thread::spawn(move || mux.pump(stream));
    }

    /// 이쪽 소켓에서 읽어 건너편으로 — 허락받은 만큼만.
    fn pump(&self, stream: Arc<Stream>) {
        let mut buf = vec![0u8; MAX_PAYLOAD];
        let mut source = &stream.socket;
        loop {
            let allow = {
                let mut credit = stream.credit.lock().unwrap();
                while credit.0 <= 0 && !self.is_closed() && !stream.gone.load(Ordering::SeqCst) {
                    credit = stream.wake.wait_timeout(credit, Duration::from_millis(500)).unwrap().0;
                }
                (credit.0.max(0) as usize).min(buf.len())
            };
            if self.is_closed() || stream.gone.load(Ordering::SeqCst) {
                return;
            }
            match source.read(&mut buf[..allow]) {
                Ok(0) => {
                    self.send(encode(CLOSE, stream.id, &[]));
                    return;
                }
                Ok(n) => {
                    stream.credit.lock().unwrap().0 -= n as i64;
                    self.send(encode(DATA, stream.id, &buf[..n]));
                }
                Err(_) => {
                    self.drop_stream(stream.id, true);
                    return;
                }
            }
        }
    }

    /// 건너편에서 온 데이터를 이쪽 소켓에 쓰고, 비운 만큼 다시 허락한다.
    fn deliver(&self, stream: &Arc<Stream>, data: &[u8]) {
        if (&stream.socket).write_all(data).is_err() {
            self.drop_stream(stream.id, true);
            return;
        }
        let give = {
            let mut credit = stream.credit.lock().unwrap();
            credit.1 += data.len() as i64;
            if credit.1 >= INITIAL_WINDOW / 4 { std::mem::take(&mut credit.1) } else { 0 }
        };
        if give > 0 {
            self.send(encode(WINDOW, stream.id, &(give as u32).to_be_bytes()));
        }
    }

    fn accept_loop(self: Arc<Self>, door: TcpListener) {
        let _ = door.set_nonblocking(true);
        while !self.is_closed() {
            match door.accept() {
                Ok((socket, _)) => {
                    let _ = socket.set_nonblocking(false);
                    let id = self.next_stream.fetch_add(2, Ordering::SeqCst);
                    // OPEN이 그 흐름의 첫 데이터보다 먼저 차선에 오른다(둘 다 이 스레드·펌프 스레드 순서).
                    self.send(encode(OPEN, id, &[]));
                    self.add(id, socket);
                }
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => std::thread::sleep(Duration::from_millis(15)),
                Err(_) => return,
            }
        }
    }
}

/// 통로 하나(= 꽂힌 케이블 하나)를 맡는다: 맞추고 → 다중화기를 올리고 → 틀이 깨지면 다시 맞춘다. 통로가 죽으면 돌아온다.
/// `on_peer(소개, 문 포트)`: 건너편과 이어졌다. `on_down(소개)`: 그 연결이 끝났다. `server_port`: 건너편이 연 흐름을 이을 이쪽 엔진 서버(0이면 끊는다).
pub fn run_link(
    channel: Arc<dyn Channel>,
    host: bool,
    hello: &dyn Fn() -> Hello,
    server_port: &dyn Fn() -> u16,
    on_peer: &dyn Fn(&Hello, u16),
    on_down: &dyn Fn(&Hello),
    stopped: &AtomicBool,
) -> io::Error {
    let mut barren = 0;
    loop {
        if stopped.load(Ordering::SeqCst) {
            return io::Error::other("stopped");
        }
        if barren >= 8 {
            return io::Error::other("no usable session on this link");
        }
        let mut nonce = [0u8; NONCE];
        rand::RngCore::fill_bytes(&mut rand::thread_rng(), &mut nonce);
        let leftover = match sync(channel.as_ref(), &nonce) {
            Ok(rest) => rest,
            Err(e) => return e,
        };
        let door = match TcpListener::bind((Ipv4Addr::LOCALHOST, 0)) {
            Ok(d) => d,
            Err(e) => return e,
        };
        let door_port = door.local_addr().map(|a| a.port()).unwrap_or(0);
        let mux = Arc::new(Mux {
            channel: channel.clone(),
            host,
            closed: AtomicBool::new(false),
            dead: AtomicBool::new(false),
            lanes: Mutex::new(Lanes::default()),
            lane_wake: Condvar::new(),
            streams: Mutex::new(HashMap::new()),
            next_stream: AtomicU32::new(if host { 1 } else { 2 }),
        });
        let writer = {
            let mux = mux.clone();
            std::thread::spawn(move || mux.write_loop())
        };
        mux.send(PREFACE.to_vec());
        mux.send(encode(HELLO, 0, serde_json::to_string(&hello()).unwrap_or_default().as_bytes()));
        let acceptor = {
            let mux = mux.clone();
            std::thread::spawn(move || mux.accept_loop(door))
        };
        let mut peer: Option<Hello> = None;
        let end = read_session(&mux, leftover, server_port, &mut |h| {
            on_peer(&h, door_port);
            peer = Some(h);
        });
        mux.close();
        let _ = acceptor.join();
        let _ = writer.join();
        match &peer {
            Some(p) => {
                barren = 0;
                on_down(p);
            }
            None => barren += 1,
        }
        match end {
            ReadEnd::Dead(e) => return e,
            ReadEnd::Garbled(_) if mux.dead.load(Ordering::SeqCst) => return io::Error::other("usb write failed"),
            // 틀이 깨졌다 — 같은 통로에서 다시 맞춘다.
            ReadEnd::Garbled(why) => log::debug!("usb link resync: {why}"),
        }
    }
}

fn read_session(mux: &Arc<Mux>, leftover: Vec<u8>, server_port: &dyn Fn() -> u16, on_hello: &mut dyn FnMut(Hello)) -> ReadEnd {
    let mut reader = Reader { channel: mux.channel.as_ref(), buffer: leftover, chunk: vec![0u8; 16384] };
    match reader.take(PREFACE.len()) {
        Ok(p) if p == PREFACE => {}
        Ok(_) => return ReadEnd::Garbled("bad preface".into()),
        Err(e) => return e,
    }
    loop {
        let (kind, id, payload) = match reader.frame() {
            Ok(f) => f,
            Err(e) => return e,
        };
        if mux.is_closed() {
            return ReadEnd::Garbled("closed".into());
        }
        match kind {
            HELLO => match serde_json::from_slice::<Hello>(&payload) {
                Ok(h) => on_hello(h),
                Err(_) => return ReadEnd::Garbled("bad hello".into()),
            },
            OPEN => {
                // 건너편이 연 흐름 → 이쪽 엔진 서버로. 번호의 홀짝이 건너편 역할과 맞아야 한다. 본문 있는 OPEN(서비스 흐름)은 받지 않는다.
                let from_host = id % 2 == 1;
                let port = server_port();
                let known = mux.streams.lock().unwrap().contains_key(&id);
                let socket = (id != 0 && from_host != mux.host && !known && payload.is_empty() && port > 0)
                    .then(|| TcpStream::connect_timeout(&(Ipv4Addr::LOCALHOST, port).into(), Duration::from_secs(5)).ok())
                    .flatten();
                match socket {
                    Some(socket) => mux.add(id, socket),
                    None => mux.send(encode(RESET, id, &[])),
                }
            }
            DATA => {
                let stream = mux.streams.lock().unwrap().get(&id).cloned();
                if let Some(s) = stream {
                    mux.deliver(&s, &payload);
                }
            }
            WINDOW if payload.len() == 4 => {
                let stream = mux.streams.lock().unwrap().get(&id).cloned();
                if let Some(s) = stream {
                    s.credit.lock().unwrap().0 += i64::from(u32::from_be_bytes([payload[0], payload[1], payload[2], payload[3]]));
                    s.wake.notify_all();
                }
            }
            CLOSE => {
                let stream = mux.streams.lock().unwrap().get(&id).cloned();
                if let Some(s) = stream {
                    let _ = s.socket.shutdown(Shutdown::Write);
                }
            }
            RESET => mux.drop_stream(id, false),
            PING => mux.send(encode(PONG, 0, &payload)),
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    /// 메모리 통로 한쪽 — 조각내어 건넨다(케이블처럼).
    struct Pipe {
        tx: Mutex<Option<mpsc::Sender<Vec<u8>>>>,
        rx: Mutex<mpsc::Receiver<Vec<u8>>>,
        held: Mutex<Vec<u8>>,
        cut: usize,
    }

    impl Channel for Pipe {
        fn read(&self, buf: &mut [u8]) -> io::Result<usize> {
            let mut held = self.held.lock().unwrap();
            if held.is_empty() {
                *held = self.rx.lock().unwrap().recv().map_err(|_| io::Error::from(io::ErrorKind::BrokenPipe))?;
            }
            let n = held.len().min(buf.len());
            buf[..n].copy_from_slice(&held[..n]);
            held.drain(..n);
            Ok(n)
        }
        fn write_all(&self, data: &[u8]) -> io::Result<()> {
            let tx = self.tx.lock().unwrap();
            let tx = tx.as_ref().ok_or(io::ErrorKind::BrokenPipe)?;
            for part in data.chunks(self.cut) {
                tx.send(part.to_vec()).map_err(|_| io::Error::from(io::ErrorKind::BrokenPipe))?;
            }
            Ok(())
        }
        fn close(&self) {
            self.tx.lock().unwrap().take();
        }
    }

    fn pair(cut: usize) -> (Arc<Pipe>, Arc<Pipe>) {
        let (atx, brx) = mpsc::channel();
        let (btx, arx) = mpsc::channel();
        let end = |tx, rx| Arc::new(Pipe { tx: Mutex::new(Some(tx)), rx: Mutex::new(rx), held: Mutex::new(vec![]), cut });
        (end(atx, arx), end(btx, brx))
    }

    fn hello(platform: &str, port: u16) -> Hello {
        Hello { version: 1, fingerprint: "AB".repeat(32), alias: platform.into(), platform: platform.into(), server_port: port, services: None }
    }

    /// 받은 것을 뒤집어 돌려주는 서버(엔진 서버 대신).
    fn echo_server() -> u16 {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for socket in listener.incoming().flatten() {
                std::thread::spawn(move || {
                    let mut socket = socket;
                    let mut all = Vec::new();
                    socket.read_to_end(&mut all).unwrap();
                    all.reverse();
                    socket.write_all(&all).unwrap();
                });
            }
        });
        port
    }

    #[test]
    fn frames_match_the_shared_contract() {
        let contract: serde_json::Value = serde_json::from_str(include_str!("../../contracts/usb_link_frames.json")).unwrap();
        assert_eq!(hex::encode(PREFACE), contract["preface"]);
        assert_eq!(MAX_PAYLOAD as u64, contract["maxPayload"]);
        assert_eq!(INITIAL_WINDOW as u64, contract["initialWindow"]);
        for (name, value) in [("hello", HELLO), ("open", OPEN), ("data", DATA), ("close", CLOSE), ("reset", RESET), ("ping", PING), ("pong", PONG), ("window", WINDOW)] {
            assert_eq!(contract["types"][name], value, "{name}");
        }
        for f in contract["frames"].as_array().unwrap() {
            let payload = hex::decode(f["payloadHex"].as_str().unwrap()).unwrap();
            assert_eq!(hex::encode(encode(f["type"].as_u64().unwrap() as u8, f["stream"].as_u64().unwrap() as u32, &payload)), f["hex"], "{}", f["name"]);
        }
        let sample = contract["frames"][0]["payloadHex"].as_str().unwrap();
        let parsed: Hello = serde_json::from_slice(&hex::decode(sample).unwrap()).unwrap();
        assert_eq!((parsed.platform.as_str(), parsed.server_port), ("macos", 53317));
        assert!(serde_json::to_string(&hello("windows", 53317)).unwrap().contains("\"serverPort\":53317"));
    }

    #[test]
    fn both_ends_carry_streams_over_a_chopped_link_after_stale_bytes() {
        let (a, b) = pair(700);
        // 이전 연결이 남긴 바이트가 통로에 있다.
        b.write_all(b"NBUSB1\n\x03stale-bytes-from-an-old-session").unwrap();
        let (host_port, accessory_port) = (echo_server(), echo_server());
        let (tx, rx) = mpsc::channel::<(bool, u16)>();
        let stop = Arc::new(AtomicBool::new(false));
        for (channel, host, port) in [(a.clone(), true, host_port), (b.clone(), false, accessory_port)] {
            let (tx, stop) = (tx.clone(), stop.clone());
            std::thread::spawn(move || {
                let tx = Mutex::new(tx);
                run_link(channel, host, &|| hello(if host { "windows" } else { "android" }, port), &|| port, &|_, door| tx.lock().unwrap().send((host, door)).unwrap(), &|_| {}, &stop);
            });
        }
        let mut doors = HashMap::new();
        for _ in 0..2 {
            let (host, door) = rx.recv_timeout(Duration::from_secs(10)).expect("both sides meet");
            doors.insert(host, door);
        }
        // 양쪽에서 동시에, 창(256 KiB)보다 큰 것을 보낸다.
        let jobs: Vec<_> = [true, false, true]
            .into_iter()
            .enumerate()
            .map(|(i, host)| {
                let door = doors[&host];
                std::thread::spawn(move || {
                    let data: Vec<u8> = (0..1_500_000u32).map(|n| (n.wrapping_mul(31).wrapping_add(i as u32) % 251) as u8).collect();
                    let mut socket = TcpStream::connect((Ipv4Addr::LOCALHOST, door)).unwrap();
                    let mut reading = socket.try_clone().unwrap();
                    let reader = std::thread::spawn(move || {
                        let mut back = Vec::new();
                        reading.read_to_end(&mut back).unwrap();
                        back
                    });
                    socket.write_all(&data).unwrap();
                    socket.shutdown(Shutdown::Write).unwrap();
                    let mut back = reader.join().unwrap();
                    back.reverse();
                    assert!(back == data, "stream {i} came back intact");
                })
            })
            .collect();
        for job in jobs {
            job.join().unwrap();
        }
        stop.store(true, Ordering::SeqCst);
        a.close();
        b.close();
    }

    #[test]
    fn a_dead_link_ends_the_runner() {
        let (a, b) = pair(4096);
        let stop = AtomicBool::new(false);
        let closer = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(200));
            b.close();
            drop(b);
        });
        let error = run_link(a, true, &|| hello("windows", 0), &|| 0, &|_, _| {}, &|_| {}, &stop);
        closer.join().unwrap();
        assert!(matches!(error.kind(), io::ErrorKind::BrokenPipe | io::ErrorKind::UnexpectedEof), "{error:?}");
    }
}
