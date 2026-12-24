//! The only control plane is stdin from the parent. Each channel can fail,
//! restart or stop without taking down other routes or the daemon.
use anyhow::{Result, ensure};
pub use dwo_connect_api::Grant;
use dwo_connect_api::{Config, PROVIDERS, Status};
use sha2::{Digest, Sha256};
use std::{collections::HashMap, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, BufReader},
    sync::watch,
    task::JoinHandle,
};

pub(super) fn report(channel: &str, state: &str, endpoint: Option<String>) {
    let message = Status {
        channel: channel.into(),
        state: state.into(),
        endpoint,
    };
    if let Ok(line) = serde_json::to_string(&message) {
        println!("{line}");
    }
}

pub fn connected(channel: &str, endpoint: String) {
    report(channel, "connected", Some(endpoint));
}

async fn attach(client: &opentunnel::Client, port: u16) -> Result<opentunnel::Tunnel> {
    let target = format!("127.0.0.1:{port}");
    let tunnel = client.connect("dwo", [("dwo".to_owned(), target.into())].into())?;
    tunnel.ready().await?;
    Ok(tunnel)
}

async fn opentunnel(root: &std::path::Path, port: u16) -> Result<()> {
    use opentunnel::{Client, ClientOptions, State, Storage};
    let client = Client::new(ClientOptions {
        storage: Some(Storage::at(root.join("opentunnel"))),
        ..Default::default()
    });
    let identity = client.ensure("dwo").await?;
    let mut tunnel = attach(&client, port).await?;
    let mut status = tunnel.status_watch();
    loop {
        match status.borrow_and_update().state {
            State::Connected => {
                connected("opentunnel", format!("wss://dwo.{}/", identity.hostname))
            }
            State::Stopped => break,
            _ => report("opentunnel", "connecting", None),
        }
        if status.changed().await.is_err() {
            break;
        }
    }
    tunnel.wait().await?;
    Ok(())
}

async fn worker(
    channel: &'static str,
    seed: [u8; 32],
    root: std::path::PathBuf,
    port: u16,
    grants: watch::Receiver<Vec<Grant>>,
) {
    loop {
        report(channel, "connecting", None);
        let result = match channel {
            "iroh" => super::iroh_net::serve(seed, port).await,
            "easytier" => super::easy::serve(seed, port, grants.clone()).await,
            "opentunnel" => opentunnel(&root, port).await,
            _ => return,
        };
        // Library errors may contain provider credentials. Only return state.
        if result.is_err() {
            report(channel, "unavailable", None);
        }
        tokio::time::sleep(Duration::from_secs(10)).await;
    }
}

pub async fn run() -> Result<()> {
    let (tx, rx) = watch::channel(Vec::<Grant>::new());
    let mut jobs = HashMap::<&str, JoinHandle<()>>::new();
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    while let Some(line) = lines.next_line().await? {
        let config: Config = serde_json::from_str(&line)?;
        ensure!(
            config
                .channels
                .iter()
                .all(|s| PROVIDERS.contains(&s.as_str()))
        );
        if *tx.borrow() != config.grants {
            tx.send_replace(config.grants);
        }
        for channel in PROVIDERS {
            if !config.channels.iter().any(|p| p == channel) {
                if let Some(job) = jobs.remove(channel) {
                    job.abort();
                    let _ = job.await;
                }
                continue;
            }
            if jobs.get(channel).is_some_and(|job| !job.is_finished()) {
                continue;
            }
            let seed = Sha256::new()
                .chain_update(channel)
                .chain_update(config.seed)
                .finalize()
                .into();
            let port = if channel == "opentunnel" {
                config.plain_port
            } else {
                config.tls_port
            };
            jobs.insert(
                channel,
                tokio::spawn(worker(channel, seed, config.root.clone(), port, rx.clone())),
            );
        }
    }
    for job in jobs.values() {
        job.abort();
    }
    Ok(())
}

#[tokio::test]
async fn tunnel_attaches_only_the_dwo_route() -> Result<()> {
    use futures_util::{SinkExt, StreamExt};
    use opentunnel::{
        Client, ClientOptions, Identity, Storage,
        protocol::{ClientMessage, ServerMessage},
    };
    use tokio_tungstenite::tungstenite::{
        Message,
        handshake::server::{Request, Response},
    };
    let root = tempfile::tempdir()?;
    let storage = Storage::at(root.path().to_owned());
    let cert = rcgen::generate_simple_self_signed(vec!["*.relay.test".to_owned()])?;
    storage.save(
        "dwo",
        &Identity {
            id: "test".into(),
            hostname: "relay.test".into(),
            token: "test-token".into(),
            private_key: cert.signing_key.serialize_pem(),
            certificate: cert.cert.pem(),
            chain: String::new(),
            certificate_expiry: "2099-01-01T00:00:00.000Z".into(),
        },
    )?;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let client = Client::new(ClientOptions {
        api: Some(format!("http://{}", listener.local_addr()?).parse()?),
        storage: Some(storage),
        ..Default::default()
    });
    let relay = async {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        // The SDK can check for a renewed certificate before or in parallel
        // with the WebSocket upgrade.
        let socket = loop {
            let (mut socket, _) = listener.accept().await?;
            let mut head = [0; 128];
            let len = socket.peek(&mut head).await?;
            if !head[..len].starts_with(b"GET /api/tunnel/test/certificate") {
                break socket;
            }
            let mut request = [0; 4096];
            socket.read(&mut request).await?;
            socket
                .write_all(
                    b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .await?;
        };
        #[allow(clippy::result_large_err)]
        let header = |req: &Request, mut res: Response| {
            assert_eq!(req.uri().path(), "/api/tunnel/test/connect");
            res.headers_mut()
                .insert("sec-websocket-protocol", "opentunnel".parse().unwrap());
            Ok(res)
        };
        let mut bridge = tokio_tungstenite::accept_hdr_async(socket, header).await?;
        let frame = bridge.next().await.unwrap()?;
        let ClientMessage::Attach { routes, token, .. } = serde_json::from_str(frame.to_text()?)?
        else {
            anyhow::bail!("missing attach")
        };
        assert_eq!(routes, ["dwo"]);
        assert_eq!(token, "test-token");
        let reply = ServerMessage::Attached {
            session: "test".into(),
            routes: vec![],
            heartbeat_ms: 15000,
            idle_timeout_ms: 45000,
        };
        bridge
            .send(Message::text(serde_json::to_string(&reply)?))
            .await?;
        Ok::<_, anyhow::Error>(bridge)
    };
    tokio::time::timeout(Duration::from_secs(5), async {
        let (tunnel, _socket) = tokio::try_join!(attach(&client, 7878), relay)?;
        drop(tunnel);
        Ok::<_, anyhow::Error>(())
    })
    .await??;
    Ok(())
}
