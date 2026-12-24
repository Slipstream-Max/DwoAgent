//! Pipe protocol. The daemon deliberately depends on this crate only, never on
//! the network SDKs. No authentication secrets belong in argv, logs or events.
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

pub const PROVIDERS: [&str; 3] = ["iroh", "easytier", "opentunnel"];

pub fn provider(id: &str) -> Option<&'static str> {
    PROVIDERS
        .into_iter()
        .find(|p| id.strip_prefix("builtin-") == Some(*p))
}

pub fn binary() -> std::io::Result<PathBuf> {
    let daemon = std::env::current_exe()?;
    let name = if cfg!(windows) {
        "dwo-connect.exe"
    } else {
        "dwo-connect"
    };
    let bundled = daemon.with_file_name("connect").join(name);
    #[cfg(debug_assertions)]
    if !bundled.is_file() {
        return Ok(daemon.with_file_name(name));
    }
    Ok(bundled)
}

#[derive(Serialize, Deserialize, PartialEq, Clone)]
pub struct Grant {
    pub id: String,
    pub key: String,
    pub expires: i64,
}

#[derive(Serialize, Deserialize)]
pub struct Config {
    pub channels: Vec<String>,
    pub root: PathBuf,
    pub seed: [u8; 32],
    pub plain_port: u16,
    pub tls_port: u16,
    pub grants: Vec<Grant>,
}

#[derive(Deserialize, Serialize)]
pub struct Status {
    pub channel: String,
    pub state: String,
    pub endpoint: Option<String>,
}
