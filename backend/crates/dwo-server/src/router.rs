//! Direct frame router speaking 100% pure DWO Native Protocol (JSON-RPC 2.0).
//!
//! Both Local IPC (line-delimited frames) and TLS WebSocket (`Message::Text`
//! frames) share [`ConnectionRouter`] directly with zero intermediate duplex
//! pipes and zero ACP wrapping.

mod watch_events;

use std::collections::HashMap;
use std::sync::Arc;

use anyhow::{Context, Result, ensure};
use dwo_host::{DEFAULT_SPINE_PAGE_TURNS, Host, SessionId, SessionViewOptions, TurnId};
use dwo_protocol::{CallerScope, RpcError, RpcEvent, RpcRequest, RpcResponse};
use serde::Serialize;
use serde_json::json;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::mpsc;
use tokio::task::{AbortHandle, JoinSet};
use tokio_util::sync::CancellationToken;

pub const MAX_MESSAGE_BYTES: usize = 16 * 1024 * 1024;
const MAX_PENDING_REQUESTS: usize = 128;

fn encode_json(value: &impl Serialize) -> Result<String> {
    Ok(serde_json::to_string(value)?)
}

pub async fn serve<S>(stream: S, host: Arc<Host>) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Send + Unpin + 'static,
{
    serve_with_peer(stream, host, None).await
}

/// Serve a local stream whose peer process id is known.
pub async fn serve_with_peer<S>(stream: S, host: Arc<Host>, peer: Option<u32>) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Send + Unpin + 'static,
{
    let (read, write) = tokio::io::split(stream);
    serve_io_with_peer(read, write, host, peer).await
}

/// All connection-owned tasks are aborted on EOF. Accepted turns belong to Host
/// and continue running when a client disconnects.
pub async fn serve_io<R, W>(read: R, write: W, host: Arc<Host>) -> Result<()>
where
    R: AsyncRead + Send + Unpin + 'static,
    W: AsyncWrite + Send + Unpin + 'static,
{
    serve_io_with_peer(read, write, host, None).await
}

pub async fn serve_io_with_peer<R, W>(
    read: R,
    mut write: W,
    host: Arc<Host>,
    peer: Option<u32>,
) -> Result<()>
where
    R: AsyncRead + Send + Unpin + 'static,
    W: AsyncWrite + Send + Unpin + 'static,
{
    let mut input = BufReader::new(read);
    let (outgoing, mut frames) = mpsc::channel::<String>(64);
    let writer = tokio::spawn(async move {
        while let Some(mut text) = frames.recv().await {
            text.push('\n');
            write.write_all(text.as_bytes()).await?;
            write.flush().await?;
        }
        Ok::<(), anyhow::Error>(())
    });

    let shutdown = host.shutdown_token();
    let mut router = ConnectionRouter::new(host, peer, CallerScope::LocalHuman, outgoing);
    let mut line = Vec::new();
    let result: Result<()> = async {
        loop {
            tokio::select! {
                read = read_frame(&mut input, &mut line) => {
                    if !read? {
                        break;
                    }
                }
                _ = shutdown.cancelled() => break,
                finished = router.tasks.join_next(), if !router.tasks.is_empty() => {
                    match finished.context("connection workers stopped")? {
                        Ok(result) => result?,
                        Err(error) if error.is_cancelled() => {}
                        Err(error) => return Err(error.into()),
                    }
                    continue;
                }
            }
            let raw = std::mem::take(&mut line);
            router.handle_frame(&raw).await?;
        }
        Ok(())
    }
    .await;

    // Abort long-running watches/subscriptions and drop router so the writer
    // finishes flushing any already-queued response (e.g. `daemon.stop`).
    router.abort_all();
    drop(router);
    let _ = tokio::time::timeout(std::time::Duration::from_secs(1), writer).await;
    result
}

/// Stateful per-connection JSON-RPC 2.0 dispatcher shared by Local IPC and
/// WebSocket connections without intermediate duplex pipes.
pub(crate) struct ConnectionRouter {
    host: Arc<Host>,
    peer: Option<u32>,
    scope: CallerScope,
    client_id: String,
    outgoing: mpsc::Sender<String>,
    subscription: Option<AbortHandle>,
    progress: Option<CancellationToken>,
    watches: HashMap<String, AbortHandle>,
    pub(crate) terminals: Option<Arc<dwo_host::ConnectionTerminals>>,
    pub(crate) tasks: JoinSet<Result<()>>,
}

impl ConnectionRouter {
    pub(crate) fn new(
        host: Arc<Host>,
        peer: Option<u32>,
        scope: CallerScope,
        outgoing: mpsc::Sender<String>,
    ) -> Self {
        Self {
            host,
            peer,
            scope,
            client_id: format!("connection-{}", uuid::Uuid::new_v4()),
            outgoing,
            subscription: None,
            progress: None,
            watches: HashMap::new(),
            terminals: None,
            tasks: JoinSet::new(),
        }
    }

    pub(crate) fn abort_all(&mut self) {
        self.tasks.abort_all();
    }

    pub(crate) async fn handle_frame(&mut self, raw: &[u8]) -> Result<()> {
        let request: RpcRequest = serde_json::from_slice(raw).context("parse RPC request")?;
        let sender = self.outgoing.clone();

        if request.jsonrpc != "2.0" || !dwo_protocol::method_allowed(&request.method) {
            sender
                .send(encode_json(&RpcResponse::failure(
                    request.id,
                    RpcError::invalid_request("invalid RPC version or method"),
                ))?)
                .await?;
            return Ok(());
        }

        if !self.scope.allows_method(&request.method) {
            let error = match self.scope {
                CallerScope::RemotePaired => RpcError::permission_denied(format!(
                    "method {} is only available from local host",
                    request.method
                )),
                _ => RpcError::invalid_request("invalid RPC version or method"),
            };
            sender
                .send(encode_json(&RpcResponse::failure(request.id, error))?)
                .await?;
            return Ok(());
        }

        if matches!(
            self.scope,
            CallerScope::RemotePaired | CallerScope::RemoteLegacy
        ) && request.method == "dwo.capabilities"
        {
            // GUI connections negotiate their actual scope on every socket.
            // They use the names only, not a description of every RPC.
            let mut capabilities = self.scope.capabilities();
            if request.params.get("compact").and_then(|v| v.as_bool()) == Some(true) {
                capabilities.method_specs.clear();
            }
            let caps = serde_json::to_value(capabilities)?;
            sender
                .send(encode_json(&RpcResponse::success(request.id, caps))?)
                .await?;
            return Ok(());
        }

        if request.method == "session.unwatch" {
            let session_id = match request.params.get("sessionId").and_then(|v| v.as_str()) {
                Some(id) if !id.is_empty() => id,
                _ => {
                    sender
                        .send(encode_json(&RpcResponse::failure(
                            request.id,
                            RpcError::invalid_params("sessionId required"),
                        ))?)
                        .await?;
                    return Ok(());
                }
            };
            let unwatched = self
                .watches
                .remove(session_id)
                .map(|handle| handle.abort())
                .is_some();
            sender
                .send(encode_json(&RpcResponse::success(
                    request.id,
                    json!({ "unwatched": unwatched }),
                ))?)
                .await?;
            return Ok(());
        }

        ensure!(
            self.tasks.len() < MAX_PENDING_REQUESTS,
            "too many in-flight requests"
        );

        let host = self.host.clone();
        let peer = self.peer;
        let client_id = self.client_id.clone();

        // The authenticated transport supplies the owner. Terminal input and
        // output must not be retained in the host's idempotency cache.
        if request.method.starts_with("terminal.") {
            let Some(terminals) = self.terminals.clone() else {
                sender
                    .send(encode_json(&RpcResponse::failure(
                        request.id,
                        RpcError::permission_denied("paired device required"),
                    ))?)
                    .await?;
                return Ok(());
            };
            self.tasks.spawn(async move {
                let response = match terminals
                    .dispatch(&host, &request.method, request.params)
                    .await
                {
                    Ok(value) => RpcResponse::success(request.id, value),
                    Err(error) => RpcResponse::failure(request.id, RpcError::from_anyhow(&error)),
                };
                sender.send(encode_json(&response)?).await?;
                Ok(())
            });
            return Ok(());
        }

        if matches!(
            request.method.as_str(),
            "session.progress.watch" | "session.progress.unwatch"
        ) {
            let previous = self.progress.take();
            if let Some(previous) = &previous {
                previous.cancel();
            }
            if request.method == "session.progress.unwatch" {
                sender
                    .send(encode_json(&RpcResponse::success(
                        request.id,
                        json!({"unwatched": previous.is_some()}),
                    ))?)
                    .await?;
                return Ok(());
            }
            let cancel = CancellationToken::new();
            self.progress = Some(cancel.clone());
            self.tasks.spawn(async move {
                // A replacement stops delivery but still lets an in-flight
                // request receive its RPC response instead of timing out.
                let mut watch = match host.watch_session_progress(peer, request.params).await {
                    Ok(watch) => watch,
                    Err(error) => {
                        sender
                            .send(encode_json(&RpcResponse::failure(
                                request.id,
                                RpcError::from_anyhow(&error),
                            ))?)
                            .await?;
                        return Ok(());
                    }
                };
                let mut last = watch.latest();
                sender
                    .send(encode_json(&RpcResponse::success(
                        request.id,
                        serde_json::to_value(&last)?,
                    ))?)
                    .await?;
                tokio::select! {
                    biased;
                    _ = cancel.cancelled() => Ok(()),
                    result = async {
                        while last.action != "removed" {
                            // The watch channel retains only the latest state.
                            // After quiet periods the next change is immediate.
                            tokio::time::sleep(std::time::Duration::from_millis(300)).await;
                            if !watch.changed().await {
                                break;
                            }
                            let next = watch.latest();
                            if next == last {
                                continue;
                            }
                            sender.send(encode_json(&RpcEvent::new(
                                "session.progress",
                                serde_json::to_value(&next)?,
                            ))?).await?;
                            last = next;
                        }
                        Ok::<(), anyhow::Error>(())
                    } => result,
                }
            });
            return Ok(());
        }

        if request.method == "event.subscribe" {
            if let Some(task) = self.subscription.take() {
                task.abort();
            }
            self.subscription = Some(self.tasks.spawn(async move {
                let state =
                    request.params.get("sessionState").and_then(|v| v.as_bool()) == Some(true);
                let filter = request.params.get("event").and_then(|v| v.as_str());
                let stream = host.subscribe_events_from(peer, &request.params).await;
                let (replay, mut events) = match stream {
                    Ok(stream) => stream,
                    Err(error) => {
                        sender
                            .send(encode_json(&RpcResponse::failure(
                                request.id,
                                RpcError::from_anyhow(&error),
                            ))?)
                            .await?;
                        return Ok(());
                    }
                };
                let mut cursor = replay.next_cursor;
                sender
                    .send(encode_json(&RpcResponse::success(
                        request.id,
                        serde_json::to_value(replay)?,
                    ))?)
                    .await?;
                loop {
                    let pending = match events.recv().await {
                        Ok(event) => vec![event],
                        Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                            // Reattach before reading the history. A gap beyond
                            // retention remains visible in the sequence numbers.
                            let (page, receiver) = host
                                .subscribe_events(Some(cursor), usize::MAX, filter)
                                .await;
                            events = receiver;
                            page.events
                        }
                        Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    };
                    for mut event in pending {
                        // The receiver was attached before reading the page.
                        if event.seq <= cursor {
                            continue;
                        }
                        cursor = event.seq;
                        if filter.is_some_and(|name| name != event.event) {
                            continue;
                        }
                        if state {
                            event.include_session_state();
                        }
                        sender
                            .send(encode_json(&RpcEvent::new(
                                event.event,
                                json!({"seq": event.seq, "params": event.params}),
                            ))?)
                            .await?;
                    }
                }
                Ok(())
            }));
            return Ok(());
        }

        if request.method == "session.watch" {
            // Revision is a high-water mark for clients opting into text batches.
            // Preserve one frame per revision for all existing subscribers.
            let coalesce = matches!(
                self.scope,
                CallerScope::RemotePaired | CallerScope::RemoteLegacy
            ) && request
                .params
                .get("coalesceDeltas")
                .and_then(|v| v.as_bool())
                == Some(true);
            let session_key = request
                .params
                .get("sessionId")
                .and_then(|v| v.as_str())
                .map(str::to_owned);
            if let Some(key) = session_key.as_deref()
                && let Some(prev) = self.watches.remove(key)
            {
                prev.abort();
            }
            let handle = self.tasks.spawn(async move {
                let since_seq = request.params.get("sinceSeq").and_then(|v| v.as_u64());
                let watched = async {
                    let id = request
                        .params
                        .get("sessionId")
                        .and_then(|v| v.as_str())
                        .context("sessionId required")?;
                    let id = SessionId::parse(id.to_owned()).map_err(anyhow::Error::msg)?;
                    let turns = request
                        .params
                        .get("turns")
                        .and_then(|v| v.as_u64())
                        .map(|n| n as usize)
                        .unwrap_or(3);
                    let spine_limit = request
                        .params
                        .get("spineLimit")
                        .and_then(|v| v.as_u64())
                        .map(|n| n as usize)
                        .unwrap_or(DEFAULT_SPINE_PAGE_TURNS);
                    let after_turn_id = request
                        .params
                        .get("afterTurnId")
                        .and_then(|v| v.as_str())
                        .map(|raw| TurnId::parse(raw.to_owned()).map_err(anyhow::Error::msg))
                        .transpose()?;
                    let options = SessionViewOptions {
                        turns,
                        spine_limit,
                        after_turn_id,
                        since_seq,
                    };
                    host.watch_session_with_options(&id, options).await
                }
                .await;
                let watched = match watched {
                    Ok(watched) => watched,
                    Err(error) => {
                        sender
                            .send(encode_json(&RpcResponse::failure(
                                request.id,
                                RpcError::from_anyhow(&error),
                            ))?)
                            .await?;
                        return Ok(());
                    }
                };
                sender
                    .send(encode_json(&RpcResponse::success(
                        request.id,
                        serde_json::to_value(&watched.view)?,
                    ))?)
                    .await?;
                let mut events = watch_events::WatchEvents::new(watched.events, coalesce);
                while let Some(event) = events.recv().await {
                    if since_seq.is_some_and(|s| {
                        if event.payload.is_durable() {
                            event.seq <= s
                        } else {
                            event.seq < s
                        }
                    }) {
                        continue;
                    }
                    sender
                        .send(encode_json(&RpcEvent::new(
                            "session.event",
                            serde_json::to_value(event)?,
                        ))?)
                        .await?;
                }
                Ok(())
            });
            if let Some(key) = session_key {
                self.watches.insert(key, handle);
            }
            return Ok(());
        }

        self.tasks.spawn(async move {
            let result = if request.method == "session.btw"
                && request.params.get("stream").and_then(|v| v.as_bool()) == Some(true)
            {
                let session_id = request.params["sessionId"]
                    .as_str()
                    .unwrap_or_default()
                    .to_owned();
                let request_id = request.params["requestId"]
                    .as_str()
                    .unwrap_or_default()
                    .to_owned();
                let (events, rx) = mpsc::channel(32);
                let reply = host.handle_request_from_with_stream(
                    peer,
                    &client_id,
                    &request.id,
                    &request.method,
                    request.params,
                    Some(events),
                );
                stream_btw(reply, rx, &sender, &session_id, &request_id).await
            } else {
                host.handle_request_from(
                    peer,
                    &client_id,
                    &request.id,
                    &request.method,
                    request.params,
                )
                .await
            };
            let response = match result {
                Ok(value) => RpcResponse::success(request.id, value),
                Err(error) => RpcResponse::failure(request.id, RpcError::from_anyhow(&error)),
            };
            sender.send(encode_json(&response)?).await?;
            Ok(())
        });
        Ok(())
    }
}

#[cfg(test)]
mod btw_tests {
    use super::*;
    use dwo_agent_service::ModelStreamEvent;

    #[tokio::test]
    async fn btw_emits_private_text_before_reply_and_drains_the_tail() {
        let (tx, rx) = mpsc::channel(4);
        let (wire, mut frames) = mpsc::channel(4);
        let (resume, wait) = tokio::sync::oneshot::channel();
        let worker = tokio::spawn(async move {
            let reply = async move {
                tx.send(ModelStreamEvent::ReasoningDelta("hidden".into()))
                    .await
                    .unwrap();
                tx.send(ModelStreamEvent::TextDelta("前".into()))
                    .await
                    .unwrap();
                wait.await.unwrap();
                tx.send(ModelStreamEvent::TextDelta("后".into()))
                    .await
                    .unwrap();
                Ok(json!({"answer":"前后"}))
            };
            stream_btw(reply, rx, &wire, "parent", "side").await
        });
        let expected = |text: &str| {
            json!({"jsonrpc":"2.0","method":"session.btw.delta",
            "params":{"sessionId":"parent","requestId":"side","text":text}})
        };
        let first = tokio::time::timeout(std::time::Duration::from_secs(3), frames.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&first).unwrap(),
            expected("前")
        );
        assert!(!worker.is_finished());
        resume.send(()).unwrap();
        assert_eq!(worker.await.unwrap().unwrap(), json!({"answer":"前后"}));
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&frames.recv().await.unwrap()).unwrap(),
            expected("后")
        );
        assert!(frames.recv().await.is_none());
    }
}

/// Forward only answer text, and only to the requesting connection. Keep
/// polling the model while receiving, then drain the last buffered deltas
/// before the definitive RPC response. Dropping this task cancels both.
async fn stream_btw(
    reply: impl std::future::Future<Output = Result<serde_json::Value>>,
    mut rx: mpsc::Receiver<dwo_agent_service::ModelStreamEvent>,
    sender: &mpsc::Sender<String>,
    session_id: &str,
    request_id: &str,
) -> Result<serde_json::Value> {
    tokio::pin!(reply);
    let mut done = None;
    loop {
        tokio::select! {
            result = &mut reply, if done.is_none() => {
                done = Some(result?);
                rx.close();
            }
            event = rx.recv() => match event {
                Some(dwo_agent_service::ModelStreamEvent::TextDelta(text)) if !text.is_empty() => {
                    sender.send(encode_json(&RpcEvent::new("session.btw.delta", json!({
                        "sessionId": session_id, "requestId": request_id, "text": text,
                    })))?).await?;
                }
                Some(_) => {}
                None => return match done {
                    Some(answer) => Ok(answer),
                    None => reply.await,
                },
            }
        }
    }
}

/// Cancellation-safe line frame reader: partial bytes stay in `line` when
/// another `select!` branch wins.
pub(crate) async fn read_frame<R: AsyncRead + Unpin>(
    input: &mut BufReader<R>,
    line: &mut Vec<u8>,
) -> Result<bool> {
    loop {
        let bytes = input.fill_buf().await?;
        if bytes.is_empty() {
            ensure!(line.is_empty(), "truncated connection message");
            return Ok(false);
        }
        let length = bytes
            .iter()
            .position(|byte| *byte == b'\n')
            .map(|i| i + 1)
            .unwrap_or(bytes.len());
        ensure!(
            line.len() + length <= MAX_MESSAGE_BYTES,
            "connection message exceeds size limit"
        );
        let complete = bytes[length - 1] == b'\n';
        line.extend_from_slice(&bytes[..length]);
        input.consume(length);
        if complete {
            return Ok(true);
        }
    }
}
