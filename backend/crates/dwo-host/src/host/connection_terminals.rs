//! Interactive terminals are owned by one paired WebSocket connection.
//! Never put keystrokes, handles or output in the shared request cache / event log.
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, Result, ensure};
use dwo_protocol::TypedRpcError;
use dwo_pty::{SpawnedProcess, TerminalSize};
use serde_json::{Value, json};
use tokio::sync::Mutex;

use super::{Host, session_api::parse_session};

pub struct ConnectionTerminals {
    device_id: String,
    tabs: Mutex<HashMap<String, Arc<Tab>>>,
}

struct Tab {
    process: dwo_pty::ProcessHandle,
    output: Mutex<Output>,
    #[cfg(windows)]
    job: Option<Arc<dwo_pty::ProcessJob>>,
}

struct Output {
    rx: tokio::sync::mpsc::Receiver<Vec<u8>>,
    remainder: Vec<u8>,
}

impl Drop for Tab {
    fn drop(&mut self) {
        #[cfg(windows)]
        if let Some(job) = &self.job {
            job.terminate();
        }
        self.process.request_terminate_tree();
    }
}

impl Output {
    async fn read(&mut self) -> Value {
        let disconnected =
            match tokio::time::timeout(Duration::from_millis(480), self.rx.recv()).await {
                Ok(Some(bytes)) => {
                    self.remainder.extend(bytes);
                    while self.remainder.len() < 32 * 1024 {
                        let Ok(bytes) = self.rx.try_recv() else { break };
                        self.remainder.extend(bytes);
                    }
                    self.rx.is_closed() && self.rx.is_empty()
                }
                Ok(None) => true,
                Err(_) => false,
            };
        let mut bytes = std::mem::take(&mut self.remainder);
        // PTY read boundaries can split a UTF-8 scalar.
        if !disconnected {
            let tail = bytes.len().saturating_sub(4);
            if let Some(at) = bytes[tail..].iter().rposition(|&b| b & 0xc0 != 0x80)
                && let Err(err) = std::str::from_utf8(&bytes[tail + at..])
                && err.error_len().is_none()
            {
                self.remainder = bytes.split_off(tail + at);
            }
        }
        json!({"output": String::from_utf8_lossy(&bytes), "exited": disconnected})
    }
}

impl ConnectionTerminals {
    pub fn new(device_id: String) -> Self {
        Self {
            device_id,
            tabs: Mutex::default(),
        }
    }

    pub async fn dispatch(&self, host: &Host, method: &str, params: Value) -> Result<Value> {
        if params.get("agentOriginClaim").is_some()
            || !host.device_terminal_allowed(&self.device_id).await?
        {
            return Err(TypedRpcError::permission_denied("terminal permission required").into());
        }
        if method == "terminal.open" {
            let id = parse_session(params)?;
            let cwd = host.service.status(&id).await?.record.info.cwd;
            let mut tabs = self.tabs.lock().await;
            ensure!(tabs.len() < 4, "terminal limit reached");
            let env = shell_environment();
            #[cfg(windows)]
            let (shell, args) = (
                format!(
                    r"{}\System32\WindowsPowerShell\v1.0\powershell.exe",
                    std::env::var("SystemRoot")?
                ),
                vec!["-NoLogo".into(), "-NoProfile".into()],
            );
            #[cfg(unix)]
            let (shell, args) = (String::from("/bin/sh"), vec!["-i".into()]);
            let SpawnedProcess {
                session,
                stdout_rx,
                #[cfg(windows)]
                job,
                ..
            } = dwo_pty::spawn_pty_process(
                &shell,
                &args,
                &cwd,
                &env,
                &None,
                TerminalSize { rows: 30, cols: 60 },
            )
            .await?;
            let tab = Tab {
                process: session,
                output: Mutex::new(Output {
                    rx: stdout_rx,
                    remainder: Vec::new(),
                }),
                #[cfg(windows)]
                job,
            };
            let key = uuid::Uuid::new_v4().to_string();
            tabs.insert(key.clone(), Arc::new(tab));
            return Ok(json!({"terminalId":key,"cwd":cwd,"output":"","exited":false}));
        }
        let key = params["terminalId"]
            .as_str()
            .context("missing terminal id")?;
        if method == "terminal.close" {
            let closed = self.tabs.lock().await.remove(key).is_some();
            return Ok(json!({"closed":closed}));
        }
        let tab = self
            .tabs
            .lock()
            .await
            .get(key)
            .cloned()
            .context("terminal not found")?;
        match method {
            "terminal.read" => {
                let mut output = tab
                    .output
                    .try_lock()
                    .context("terminal read already pending")?;
                Ok(output.read().await)
            }
            "terminal.write" => {
                let input = params["input"].as_str().context("missing input")?;
                ensure!(
                    !input.is_empty() && input.len() <= 16 * 1024,
                    "invalid input length"
                );
                ensure!(!tab.process.has_exited(), "terminal exited");
                tab.process
                    .writer_sender()
                    .try_send(input.as_bytes().to_owned())
                    .map_err(|_| anyhow::anyhow!("terminal not writable"))?;
                Ok(json!({}))
            }
            _ => anyhow::bail!("unknown terminal method"),
        }
    }
}

fn shell_environment() -> HashMap<String, String> {
    // Forward the human's shell paths, never daemon transport or provider secrets.
    let mut vars = HashMap::new();
    for name in [
        "HOME",
        "PATH",
        "USER",
        "LOGNAME",
        "SHELL",
        "LANG",
        "LC_CTYPE",
        "TMPDIR",
        "TEMP",
        "TMP",
        "SystemRoot",
        "COMSPEC",
        "PATHEXT",
        "USERPROFILE",
        "APPDATA",
        "LOCALAPPDATA",
        "ProgramFiles",
        "ProgramData",
        "HOMEDRIVE",
        "HOMEPATH",
        "USERNAME",
        "PSModulePath",
        "windir",
    ] {
        if let Ok(value) = std::env::var(name) {
            vars.insert(name.to_string(), value);
        }
    }
    vars.insert("TERM".into(), "xterm-256color".into());
    vars
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn terminal_output_respects_utf8_boundaries() {
        let (tx, rx) = tokio::sync::mpsc::channel(2);
        let mut output = Output {
            rx,
            remainder: vec![],
        };
        let input = "ok中文".as_bytes();
        tx.send(input[..4].to_vec()).await.unwrap();
        assert_eq!(output.read().await["output"], "ok");
        tx.send(input[4..].to_vec()).await.unwrap();
        drop(tx);
        assert_eq!(output.read().await, json!({"output":"中文","exited":true}));
    }
}
