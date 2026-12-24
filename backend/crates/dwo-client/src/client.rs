use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use anyhow::{Context, Result, bail};
use dwo_protocol::{RpcRequest, RpcResponse};
use futures::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::{Mutex, mpsc, oneshot};
use tokio_tungstenite::tungstenite::Message;

use crate::endpoint::endpoint_result;
use crate::local::{RpcRejected, connect_client};
use crate::remote::{RemoteConfig, connect_websocket};

#[derive(Debug, Clone)]
pub enum DwoTarget {
    /// Local daemon via Named Pipe / Unix Domain Socket.
    Local { endpoint: Option<String> },
    /// Remote daemon via TLS WebSocket + Bearer token.
    Remote(RemoteConfig),
}

impl Default for DwoTarget {
    fn default() -> Self {
        Self::Local { endpoint: None }
    }
}

type PendingMap = Arc<Mutex<HashMap<String, oneshot::Sender<Result<Value>>>>>;
type WatchMap = Arc<Mutex<HashMap<String, mpsc::Sender<Value>>>>;

/// Persistent multiplexed DWO Native Protocol client.
///
/// Works identically over Local IPC, Remote TLS WebSocket, or an in-memory duplex
/// stream in tests. Cloning shares the underlying connection cleanly.
#[derive(Clone)]
pub struct DwoClient {
    outbound: mpsc::Sender<String>,
    pending: PendingMap,
    watches: WatchMap,
    host_events: Arc<Mutex<Option<mpsc::Sender<Value>>>>,
    closed: Arc<AtomicBool>,
}

impl DwoClient {
    pub async fn connect(target: &DwoTarget) -> Result<Self> {
        match target {
            DwoTarget::Local { endpoint } => match endpoint {
                Some(ep) => Self::connect_local_at(ep).await,
                None => Self::connect_local().await,
            },
            DwoTarget::Remote(cfg) => Self::connect_websocket(cfg).await,
        }
    }

    pub async fn connect_local() -> Result<Self> {
        let ep = endpoint_result()?;
        Self::connect_local_at(&ep).await
    }

    pub async fn connect_local_at(endpoint: &str) -> Result<Self> {
        let stream = connect_client(endpoint).await?;
        Ok(Self::from_io(stream))
    }

    pub async fn connect_websocket(config: &RemoteConfig) -> Result<Self> {
        let ws = connect_websocket(config).await?;
        let (mut sink, mut stream) = ws.split();
        let (outbound, mut out_rx) = mpsc::channel::<String>(256);
        let pending: PendingMap = Arc::new(Mutex::new(HashMap::new()));
        let watches: WatchMap = Arc::new(Mutex::new(HashMap::new()));
        let host_events: Arc<Mutex<Option<mpsc::Sender<Value>>>> = Arc::new(Mutex::new(None));
        let closed = Arc::new(AtomicBool::new(false));

        let pending_write = pending.clone();
        let watches_write = watches.clone();
        let host_write = host_events.clone();
        let closed_write = closed.clone();
        tokio::spawn(async move {
            while let Some(frame) = out_rx.recv().await {
                if sink.send(Message::Text(frame.into())).await.is_err() {
                    break;
                }
            }
            let _ = sink.close().await;
            fail_all(
                &pending_write,
                &watches_write,
                &host_write,
                &closed_write,
                "remote connection closed",
            )
            .await;
        });

        let pending_read = pending.clone();
        let watches_read = watches.clone();
        let host_read = host_events.clone();
        let closed_read = closed.clone();
        tokio::spawn(async move {
            while let Some(item) = stream.next().await {
                match item {
                    Ok(Message::Text(text)) => {
                        dispatch_inbound(&text, &pending_read, &watches_read, &host_read).await;
                    }
                    Ok(Message::Close(_)) => break,
                    Ok(_) => {}
                    Err(_) => break,
                }
            }
            fail_all(
                &pending_read,
                &watches_read,
                &host_read,
                &closed_read,
                "remote connection closed",
            )
            .await;
        });

        Ok(Self {
            outbound,
            pending,
            watches,
            host_events,
            closed,
        })
    }

    /// Wrap any `AsyncRead + AsyncWrite` byte stream (line-delimited JSON-RPC 2.0).
    pub fn from_io<S>(stream: S) -> Self
    where
        S: AsyncRead + AsyncWrite + Send + Unpin + 'static,
    {
        let (read, mut write) = tokio::io::split(stream);
        let (outbound, mut out_rx) = mpsc::channel::<String>(256);
        let pending: PendingMap = Arc::new(Mutex::new(HashMap::new()));
        let watches: WatchMap = Arc::new(Mutex::new(HashMap::new()));
        let host_events: Arc<Mutex<Option<mpsc::Sender<Value>>>> = Arc::new(Mutex::new(None));
        let closed = Arc::new(AtomicBool::new(false));

        let pending_write = pending.clone();
        let watches_write = watches.clone();
        let host_write = host_events.clone();
        let closed_write = closed.clone();
        tokio::spawn(async move {
            while let Some(mut frame) = out_rx.recv().await {
                frame.push('\n');
                if write.write_all(frame.as_bytes()).await.is_err() {
                    break;
                }
                if write.flush().await.is_err() {
                    break;
                }
            }
            fail_all(
                &pending_write,
                &watches_write,
                &host_write,
                &closed_write,
                "daemon connection closed",
            )
            .await;
        });

        let pending_read = pending.clone();
        let watches_read = watches.clone();
        let host_read = host_events.clone();
        let closed_read = closed.clone();
        tokio::spawn(async move {
            let mut reader = BufReader::new(read);
            let mut line = String::new();
            loop {
                line.clear();
                match reader.read_line(&mut line).await {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {
                        let trimmed = line.trim();
                        if !trimmed.is_empty() {
                            dispatch_inbound(trimmed, &pending_read, &watches_read, &host_read)
                                .await;
                        }
                    }
                }
            }
            fail_all(
                &pending_read,
                &watches_read,
                &host_read,
                &closed_read,
                "daemon connection closed",
            )
            .await;
        });

        Self {
            outbound,
            pending,
            watches,
            host_events,
            closed,
        }
    }

    pub async fn request(&self, method: &str, params: Value) -> Result<Value> {
        let mut params = params;
        if let (Ok(agent), Some(object)) = (std::env::var("DWO_SESSION_ID"), params.as_object_mut())
        {
            object.insert("agentOriginClaim".into(), json!(agent));
        }
        let req = RpcRequest::new(method, params);
        let id = req.id.clone();
        let encoded = serde_json::to_string(&req)?;
        let (tx, rx) = oneshot::channel();
        {
            let mut map = self.pending.lock().await;
            if self.closed.load(Ordering::Acquire) {
                bail!("daemon connection closed");
            }
            map.insert(id.clone(), tx);
        }
        if self.outbound.send(encoded).await.is_err() {
            self.pending.lock().await.remove(&id);
            bail!("daemon connection closed");
        }
        rx.await
            .context("daemon closed connection before response")?
    }

    /// Subscribe to a session's native `session.event` stream and return the initial `SessionView`.
    pub async fn watch_session(
        &self,
        session_id: &str,
        params: Value,
    ) -> Result<(Value, mpsc::Receiver<Value>)> {
        let mut object = match params {
            Value::Object(map) => map,
            _ => serde_json::Map::new(),
        };
        object.insert("sessionId".to_string(), json!(session_id));
        let (tx, rx) = mpsc::channel(256);
        self.watches.lock().await.insert(session_id.to_string(), tx);
        match self.request("session.watch", Value::Object(object)).await {
            Ok(view) => Ok((view, rx)),
            Err(error) => {
                self.watches.lock().await.remove(session_id);
                Err(error)
            }
        }
    }

    /// Detach a session watch without cancelling the daemon session's running turn.
    pub async fn unwatch_session(&self, session_id: &str) -> Result<()> {
        self.watches.lock().await.remove(session_id);
        let _ = self
            .request("session.unwatch", json!({ "sessionId": session_id }))
            .await;
        Ok(())
    }

    /// Subscribe to daemon-wide management events (`event.subscribe`).
    pub async fn subscribe_events(
        &self,
        cursor: Option<u64>,
        limit: usize,
        event: Option<&str>,
    ) -> Result<(Value, mpsc::Receiver<Value>)> {
        let (tx, rx) = mpsc::channel(256);
        *self.host_events.lock().await = Some(tx);
        let mut params = json!({ "limit": limit });
        if let Some(c) = cursor {
            params["cursor"] = json!(c);
        }
        if let Some(e) = event {
            params["event"] = json!(e);
        }
        match self.request("event.subscribe", params).await {
            Ok(replay) => Ok((replay, rx)),
            Err(error) => {
                *self.host_events.lock().await = None;
                Err(error)
            }
        }
    }
}

async fn dispatch_inbound(
    text: &str,
    pending: &PendingMap,
    watches: &WatchMap,
    host_events: &Arc<Mutex<Option<mpsc::Sender<Value>>>>,
) {
    let Ok(value) = serde_json::from_str::<Value>(text) else {
        return;
    };
    if value.get("id").is_some() {
        let Ok(response) = serde_json::from_value::<RpcResponse>(value) else {
            return;
        };
        if let Some(tx) = pending.lock().await.remove(&response.id) {
            let outcome = if let Some(error) = response.error {
                Err(RpcRejected(format!("{}: {}", error.code, error.message)).into())
            } else {
                Ok(response.result.unwrap_or(Value::Null))
            };
            let _ = tx.send(outcome);
        }
        return;
    }
    let Some(method) = value.get("method").and_then(Value::as_str) else {
        return;
    };
    if method == "session.event" {
        let session_id = value
            .pointer("/params/sessionId")
            .or_else(|| value.pointer("/params/session_id"))
            .and_then(Value::as_str);
        if let Some(session_id) = session_id {
            let sender = watches.lock().await.get(session_id).cloned();
            if let Some(sender) = sender {
                let _ = sender.send(value).await;
            }
        }
        return;
    }
    let sender = host_events.lock().await.clone();
    if let Some(sender) = sender {
        let _ = sender.send(value).await;
    }
}

async fn fail_all(
    pending: &PendingMap,
    watches: &WatchMap,
    host_events: &Arc<Mutex<Option<mpsc::Sender<Value>>>>,
    closed: &Arc<AtomicBool>,
    reason: &str,
) {
    let mut map = pending.lock().await;
    closed.store(true, Ordering::Release);
    for (_, tx) in map.drain() {
        let _ = tx.send(Err(anyhow::anyhow!("{reason}")));
    }
    watches.lock().await.clear();
    *host_events.lock().await = None;
}
