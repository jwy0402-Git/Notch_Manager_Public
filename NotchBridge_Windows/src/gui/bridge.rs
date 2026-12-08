//! 창 프로세스 ↔ Agent IPC 다리 — 별도 스레드의 tokio 런타임에서 돈다(egui 루프를 막지 않는다).
//! Agent가 다시 시작되면(설정 변경) 잠깐 다시 접속을 시도하고, 끝내 없으면 `Gone`을 보낸다.

use std::path::PathBuf;
use std::sync::mpsc;
use std::time::Duration;

use eframe::egui;
use notchbridge_windows::agent;
use notchbridge_windows::ipc::{self, Command, Message};
use notchbridge_windows::view::UiState;
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};

/// 요청에 대한 응답을 창이 어떻게 다룰지.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tag {
    Plain,
    Send,
    SettingsGet,
    SettingsSet,
    AddDevice,
    CleanupPreview,
    CleanupExecute,
    RemoveHistory,
    /// 텍스트 보내기(v0.1.3 B11).
    SendText,
    /// 메시지 본문을 읽어 클립보드로("전체 복사").
    MessageCopy,
    /// 메시지 본문을 읽어 화면에 펼친다.
    MessageView,
    RemoveMessages,
    /// Mac 연결 파일 열기(v0.1.3 B13).
    ImportConnection,
}

pub enum ToUi {
    Connected,
    Disconnected,
    State(Box<UiState>),
    Focus { page: String, files: Vec<String> },
    Reply(Tag, Result<serde_json::Value, String>),
    /// Agent가 없다(종료됨·시작 실패).
    Gone,
}

pub type Outbox = UnboundedSender<(Tag, Command)>;

pub fn start(dir: PathBuf, ctx: egui::Context, to_ui: mpsc::Sender<ToUi>) -> Outbox {
    let (tx, rx) = unbounded_channel();
    std::thread::Builder::new()
        .name("ipc-bridge".into())
        .spawn(move || match tokio::runtime::Builder::new_current_thread().enable_all().build() {
            Ok(rt) => rt.block_on(run(dir, ctx, to_ui, rx)),
            Err(e) => log::error!("bridge runtime: {e}"),
        })
        .expect("bridge thread");
    tx
}

/// Agent 다시 시작(설정 변경) 동안 다시 접속을 기다린다 — 새 Agent는 이전 잠금이 풀릴 때까지 기다렸다 뜬다.
async fn reconnect(dir: &std::path::Path) -> Option<ipc::Client> {
    for _ in 0..40 {
        tokio::time::sleep(Duration::from_millis(500)).await;
        if let Some(client) = ipc::Client::connect(dir).await {
            return Some(client);
        }
    }
    None
}

fn forward(message: Message, emit: &impl Fn(ToUi)) {
    match message {
        Message::State { state } => emit(ToUi::State(state)),
        Message::Focus { focus, files } => emit(ToUi::Focus { page: focus, files }),
        _ => {}
    }
}

async fn run(dir: PathBuf, ctx: egui::Context, to_ui: mpsc::Sender<ToUi>, mut rx: UnboundedReceiver<(Tag, Command)>) {
    let emit = |m: ToUi| {
        let _ = to_ui.send(m);
        ctx.request_repaint();
    };
    let mut first = true;
    loop {
        // 처음에는 Agent가 없으면 띄운다(창을 바로 연 경우). 끊긴 뒤에는 띄우지 않고 기다리기만 한다.
        let client = if first { agent::connect(&dir, true).await } else { reconnect(&dir).await };
        first = false;
        let Some(mut client) = client else {
            emit(ToUi::Gone);
            return;
        };
        if client.request(Command::Subscribe).await.is_err() {
            continue;
        }
        emit(ToUi::Connected);
        loop {
            tokio::select! {
                command = rx.recv() => {
                    let Some((tag, command)) = command else { return }; // 창이 닫혔다
                    let result = client.request(command).await;
                    let closed = matches!(&result, Err(e) if e == "agent closed the connection");
                    emit(ToUi::Reply(tag, result));
                    if closed { break }
                }
                message = client.next_message() => match message {
                    Some(message) => forward(message, &emit),
                    None => break,
                },
            }
        }
        emit(ToUi::Disconnected);
    }
}
