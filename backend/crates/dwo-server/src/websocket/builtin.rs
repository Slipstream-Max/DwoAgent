//! One child per active host, shared by the built-in channels.
//! Control messages travel over inherited pipes, never on a public RPC port.
use super::*;
use dwo_connect_api::{self as native, Config, Status};
use std::{net::Ipv4Addr, process::Stdio};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

fn channels(host: &Host) -> Vec<String> {
    let cfg = host.websocket_snapshot().public;
    if !cfg.enabled {
        return vec![];
    }
    cfg.channels
        .iter()
        .filter_map(|id| native::provider(id).map(str::to_owned))
        .collect()
}

fn publish(host: &Host, channel: &str, state: &str, endpoint: Option<String>) {
    host.set_tunnel_state(
        format!("builtin-{channel}"),
        TunnelState {
            state: state.into(),
            endpoint,
            detail: (state == "unavailable").then(|| "连接渠道暂不可用，正在重试".into()),
        },
    );
}

fn checked_endpoint(channel: &str, url: &str) -> Option<String> {
    if channel == "opentunnel" {
        let id = url
            .strip_prefix("wss://dwo.")?
            .strip_suffix(".opentunnel.xyz/")?;
        return (!id.is_empty()
            && id.len() <= 63
            && !id.starts_with('-')
            && !id.ends_with('-')
            && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'))
        .then(|| url.to_owned());
    }
    if !matches!(channel, "iroh" | "easytier") {
        return None;
    }
    let id = url
        .strip_prefix(&format!("{channel}://"))?
        .strip_suffix('/')?;
    (id.len() == 64 && id.bytes().all(|b| b.is_ascii_hexdigit())).then(|| url.to_owned())
}

pub(super) async fn supervise(host: Arc<Host>) -> Result<()> {
    let shutdown = host.shutdown_token();
    let (_, mut events) = host.subscribe_events(None, 1, None).await;
    loop {
        if channels(&host).is_empty() {
            host.retain_tunnel_states(&[]);
            tokio::select! {
                _ = shutdown.cancelled() => break,
                changed = wait_for_config(&mut events) => if !changed { break },
            }
            continue;
        }

        let connections = shutdown.child_token();
        tokio::select! {
            _ = shutdown.cancelled() => break,
            _ = run(&host, &connections, &mut events) => {}
        }
        connections.cancel();
        let enabled = channels(&host);
        if enabled.is_empty() {
            continue;
        }
        host.retain_tunnel_states(&host.websocket_snapshot().public.channels);
        for channel in enabled {
            publish(&host, &channel, "unavailable", None);
        }
        tokio::select! {
            _ = shutdown.cancelled() => break,
            _ = tokio::time::sleep(Duration::from_secs(8)) => {}
            changed = wait_for_config(&mut events) => if !changed { break },
        }
    }
    host.retain_tunnel_states(&[]);
    Ok(())
}

async fn wait_for_config(events: &mut tokio::sync::broadcast::Receiver<HostEvent>) -> bool {
    loop {
        match events.recv().await {
            Ok(event) if event.event == "websocket.changed" => return true,
            Ok(_) => {}
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => return true,
            Err(_) => return false,
        }
    }
}

async fn run(
    host: &Arc<Host>,
    shutdown: &CancellationToken,
    events: &mut tokio::sync::broadcast::Receiver<HostEvent>,
) -> Result<()> {
    let tls = tokio_rustls::TlsAcceptor::from(Arc::new(host.lan_tls_config().await?));
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
    let plain = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
    let permits = Arc::new(Semaphore::new(MAX_CONNECTIONS));
    let mut child = tokio::process::Command::new(native::binary()?);
    #[cfg(windows)]
    child.creation_flags(0x08000000);
    let mut child = child
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .arg("serve")
        .kill_on_drop(true)
        .spawn()?;
    let mut writer = child.stdin.take().context("connect stdin")?;
    let mut reader = BufReader::new(child.stdout.take().context("connect stdout")?).lines();
    let mut cfg = Config {
        channels: vec![],
        seed: host.connect_seed().await?,
        plain_port: plain.local_addr()?.port(),
        tls_port: listener.local_addr()?.port(),
        root: host.tunnel_storage(),
        grants: vec![],
    };
    let mut refresh = tokio::time::interval(Duration::from_secs(60));
    let mut dirty = true;
    loop {
        if dirty {
            let enabled = channels(host);
            if enabled.is_empty() {
                return Ok(());
            }
            let grants = if enabled.iter().any(|ch| ch == "easytier") {
                host.connect_grants().await?
            } else {
                vec![]
            };
            if enabled != cfg.channels || grants != cfg.grants {
                host.retain_tunnel_states(&host.websocket_snapshot().public.channels);
                for ch in &enabled {
                    if !cfg.channels.contains(ch) {
                        publish(host, ch, "connecting", None);
                    }
                }
                cfg.channels = enabled;
                cfg.grants = grants;
                let mut data = serde_json::to_vec(&cfg)?;
                data.push(b'\n');
                tokio::time::timeout(Duration::from_secs(3), writer.write_all(&data)).await??;
            }
            dirty = false;
        }
        tokio::select! {
            _=child.wait()=>return Ok(()),
            _=refresh.tick()=>dirty=true,
            event=events.recv()=>match event {
                Ok(event) => dirty = matches!(event.event.as_str(), "device.changed" | "websocket.changed"),
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_))=>dirty=true,
                Err(_)=>return Ok(())
            },
            line=reader.next_line()=>{
                let Some(line)=line? else{return Ok(())};
                let Ok(status)=serde_json::from_str::<Status>(&line) else {continue};
                if !cfg.channels.contains(&status.channel) {continue;}
                let endpoint=match status.state.as_str(){
                    "connected"=>Some(status.endpoint.as_deref().and_then(|url|checked_endpoint(&status.channel,url)).context("invalid provider endpoint")?),
                    "unavailable"|"connecting"=>None,
                    _=>continue
                };
                publish(host,&status.channel,&status.state,endpoint);
            }
            result = plain.accept(), if cfg.channels.iter().any(|ch| ch == "opentunnel") => {
                let (stream, _) = result?;
                let Ok(permit) = permits.clone().try_acquire_owned() else { continue };
                let host = host.clone();
                let shutdown = shutdown.child_token();
                tokio::spawn(async move {
                    let _ = serve_connection(stream, host, None, true, permit, shutdown).await;
                });
            }
            result=listener.accept()=>{
                let (stream,_)=result?;
                let Ok(permit)=permits.clone().try_acquire_owned() else {continue};
                let host=host.clone();
                let shutdown=shutdown.child_token();
                let tls=tls.clone();
                tokio::spawn(async move{
                    if let Ok(Ok(stream))=tokio::time::timeout(HANDSHAKE_TIMEOUT,tls.accept(stream)).await{
                        let _=serve_connection(stream,host,None,true,permit,shutdown).await;
                    }
                });
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn helper_routes_are_typed_and_restricted() {
        let route = format!("iroh://{}/", "ab".repeat(32));
        assert_eq!(checked_endpoint("iroh", &route), Some(route.clone()));
        assert!(checked_endpoint("easytier", &route).is_none());
        assert!(checked_endpoint("iroh", "iroh://localhost/").is_none());
        assert!(checked_endpoint("opentunnel", "wss://dwo.id.opentunnel.xyz/").is_some());
        for invalid in [
            "wss://other.example/",
            "wss://dwo.foo@bar.opentunnel.xyz/",
            "wss://dwo..opentunnel.xyz/",
            "wss://dwo.foo.opentunnel.xyz/?token=secret",
            "wss://dwo.foo.invalid/test.opentunnel.xyz/",
        ] {
            assert!(checked_endpoint("opentunnel", invalid).is_none());
        }
    }
}
