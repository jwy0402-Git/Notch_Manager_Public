//! notchbridge-relay — 실행 진입점.
//!
//! 비밀값(TURN 자격 비밀·접근 키)은 명령줄이 아니라 환경 변수로만 받는다(`ps`에 보이지 않게).
//!
//!   NB_TURN_SECRET=… NB_ACCESS_KEY=… notchbridge-relay \
//!       --signal 0.0.0.0:8443 --tls-cert fullchain.pem --tls-key privkey.pem \
//!       --turn 0.0.0.0:3478 --public-ip 203.0.113.10 --public-host relay.example.org --relay-ports 49160-49200

use std::time::Duration;

use anyhow::{bail, Context, Result};
use notchbridge_relay::{start, RelayConfig, TurnSettings};

fn usage() -> ! {
    eprintln!(
        "usage: notchbridge-relay --signal ADDR [--tls-cert PEM --tls-key PEM]\n\
         \x20                        [--turn ADDR --public-ip IP [--public-host HOST] [--relay-ports MIN-MAX]]\n\
         env: NB_TURN_SECRET (required with --turn), NB_ACCESS_KEY (optional)"
    );
    std::process::exit(64)
}

#[tokio::main]
async fn main() -> Result<()> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let mut args = std::env::args().skip(1);
    let mut config = RelayConfig::default();
    let (mut cert, mut key) = (None, None);
    let (mut turn_listen, mut public_ip, mut public_host, mut relay_ports) = (None, None, None, None);
    while let Some(flag) = args.next() {
        let mut value = || args.next().unwrap_or_else(|| usage());
        match flag.as_str() {
            "--signal" => config.signal_listen = value().parse().context("--signal")?,
            "--tls-cert" => cert = Some(value().into()),
            "--tls-key" => key = Some(value().into()),
            "--turn" => turn_listen = Some(value().parse().context("--turn")?),
            "--public-ip" => public_ip = Some(value().parse().context("--public-ip")?),
            "--public-host" => public_host = Some(value()),
            "--relay-ports" => {
                let v = value();
                let (a, b) = v.split_once('-').context("--relay-ports MIN-MAX")?;
                relay_ports = Some((a.parse()?, b.parse()?));
            }
            _ => usage(),
        }
    }
    config.tls = match (cert, key) {
        (Some(c), Some(k)) => Some((c, k)),
        (None, None) => None,
        _ => bail!("--tls-cert and --tls-key go together"),
    };
    config.access_key = std::env::var("NB_ACCESS_KEY").ok().filter(|k| !k.is_empty());
    if let Some(listen) = turn_listen {
        let public_ip: std::net::IpAddr = public_ip.context("--turn needs --public-ip")?;
        let secret = std::env::var("NB_TURN_SECRET").ok().filter(|s| s.len() >= 16).context("NB_TURN_SECRET (16+ chars) required with --turn")?;
        config.turn = Some(TurnSettings {
            listen,
            public_ip,
            public_host: public_host.unwrap_or_else(|| public_ip.to_string()),
            relay_bind: "0.0.0.0".into(),
            relay_ports,
            secret: secret.into_bytes(),
            credential_ttl: Duration::from_secs(12 * 3600),
        });
    }
    if config.tls.is_none() && !config.signal_listen.ip().is_loopback() {
        log::warn!("signaling without TLS on a non-loopback address — put a TLS reverse proxy in front");
    }
    let handle = start(config).await?;
    log::info!("signaling on {} (turn: {:?})", handle.signal_addr, handle.turn_addr);
    tokio::signal::ctrl_c().await?;
    handle.shutdown().await;
    Ok(())
}
