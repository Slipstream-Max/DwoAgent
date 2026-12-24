#[cfg(any(test, feature = "host"))]
use anyhow::Context;
use anyhow::Result;
use iroh::{Endpoint, endpoint::presets};
use tokio::{
    net::TcpStream,
    time::{Duration, timeout},
};

const ALPN: &[u8] = b"dwo/wss/1";

pub async fn dial(id: &str, local: TcpStream) -> Result<()> {
    let endpoint = Endpoint::bind(presets::N0).await?;
    let connection = timeout(
        Duration::from_secs(14),
        endpoint.connect(id.parse::<iroh::EndpointId>()?, ALPN),
    )
    .await??;
    let (tx, rx) = connection.open_bi().await?;
    let result = super::bridge(local, tokio::io::join(rx, tx)).await;
    connection.close(0u32.into(), b"closed");
    result
}

#[cfg(feature = "host")]
pub async fn serve(seed: [u8; 32], port: u16) -> Result<()> {
    let endpoint = Endpoint::builder(presets::N0)
        .secret_key(iroh::SecretKey::from_bytes(&seed))
        .alpns(vec![ALPN.to_vec()])
        .bind()
        .await?;
    timeout(Duration::from_secs(25), endpoint.online())
        .await
        .context("iroh relay unavailable")?;
    super::host::connected("iroh", format!("iroh://{}/", endpoint.id()));
    accept(&endpoint, port).await
}

#[cfg(any(feature = "host", test))]
async fn accept(endpoint: &Endpoint, port: u16) -> Result<()> {
    let mut peers = tokio::task::JoinSet::new();
    loop {
        tokio::select! {
            Some(_) = peers.join_next() => {}
            incoming = endpoint.accept() => {
                let incoming = incoming.context("endpoint closed")?;
                if peers.len()>=64 {incoming.refuse();continue;}
                peers.spawn(async move {
                    let (connection,(tx,rx))=timeout(Duration::from_secs(12),async {
                        let connection=incoming.await?;
                        let stream=connection.accept_bi().await?;
                        Ok::<_,anyhow::Error>((connection,stream))
                    }).await??;
                    let local=TcpStream::connect((std::net::Ipv4Addr::LOCALHOST,port)).await?;
                    let result=super::bridge(local,tokio::io::join(rx,tx)).await;
                    drop(connection);
                    result
                });
            }
        }
    }
}

#[tokio::test]
async fn quic_roundtrip() -> Result<()> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let make = || {
        Endpoint::builder(presets::Minimal)
            .relay_mode(iroh::RelayMode::Disabled)
            .clear_address_lookup()
            .clear_ip_transports()
            .bind_addr("127.0.0.1:0".parse::<std::net::SocketAddr>().unwrap())
            .unwrap()
            .alpns(vec![ALPN.to_vec()])
            .bind()
    };
    let host = make().await?;
    let addr = host.addr();
    assert_eq!(host.id().to_string().len(), 64);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    let task = tokio::spawn(async move { accept(&host, port).await });
    let client = make().await?;
    timeout(Duration::from_secs(8), async {
        let connection = client.connect(addr, ALPN).await?;
        let (mut tx, mut rx) = connection.open_bi().await?;
        tx.write_all(b"hi").await?;
        let (mut socket, _) = listener.accept().await?;
        let mut buf = [0; 2];
        socket.read_exact(&mut buf).await?;
        assert_eq!(&buf, b"hi");
        socket.write_all(b"ok").await?;
        rx.read_exact(&mut buf).await?;
        assert_eq!(&buf, b"ok");
        Ok::<_, anyhow::Error>(())
    })
    .await??;
    task.abort();
    Ok(())
}

#[tokio::test]
#[ignore = "requires n0 DNS and relay connectivity"]
async fn public_iroh_smoke() -> Result<()> {
    let host = Endpoint::builder(presets::N0)
        .alpns(vec![ALPN.to_vec()])
        .bind()
        .await?;
    timeout(Duration::from_secs(25), host.online())
        .await
        .context("relay unavailable")?;
    let client = Endpoint::bind(presets::N0).await?;
    timeout(Duration::from_secs(14), async {
        let (sending, receiving) = tokio::try_join!(
            async { Ok::<_, anyhow::Error>(client.connect(host.id(), ALPN).await?) },
            async { Ok::<_, anyhow::Error>(host.accept().await.context("closed")?.await?) }
        )?;
        let (mut tx, _rx) = sending.open_bi().await?;
        tx.write_all(b"dwo").await?;
        let (_tx, mut rx) = receiving.accept_bi().await?;
        let mut bytes = [0; 3];
        rx.read_exact(&mut bytes).await?;
        assert_eq!(&bytes, b"dwo");
        Ok::<_, anyhow::Error>(())
    })
    .await??;
    Ok(())
}
