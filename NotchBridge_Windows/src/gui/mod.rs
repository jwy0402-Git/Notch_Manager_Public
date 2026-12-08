//! NotchBridge for Windows — GUI(트레이 Agent · 창). 코어·IPC는 라이브러리(`notchbridge_windows`)에 있다.

pub mod bridge;
mod clipboard;
mod diag;
mod glow;
mod activity_page;
mod devices_page;
pub mod fonts;
mod hc;
mod history;
mod home_page;
pub mod icon;
pub mod labels;
pub mod launcher;
pub mod notify;
pub mod prompt;
mod send_page;
mod settings;
mod shell;
mod taskbar;
mod theme;
pub mod tray;
#[cfg(test)]
mod ui_tests;
mod widgets;
pub mod window;
