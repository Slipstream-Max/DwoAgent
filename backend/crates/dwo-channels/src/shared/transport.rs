use std::{
    sync::{Arc, OnceLock},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use futures::{SinkExt, StreamExt};
use serde_json::Value;
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    net::TcpStream,
    time::timeout,
};
use tokio_tungstenite::{WebSocketStream, tungstenite::Message};
use url::Url;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(12);

pub(crate) trait Io: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Io for T {}
pub(crate) type Ws = WebSocketStream<Box<dyn Io>>;

pub(crate) fn ensure_tls_provider() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}

fn tls_connector() -> Result<tokio_rustls::TlsConnector> {
    static CONNECTOR: OnceLock<std::result::Result<tokio_rustls::TlsConnector, String>> =
        OnceLock::new();
    match CONNECTOR.get_or_init(|| {
        let roots =
            rustls::RootCertStore::from_iter(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
        rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .map(|builder| {
            let config = builder.with_root_certificates(roots).with_no_client_auth();
            tokio_rustls::TlsConnector::from(Arc::new(config))
        })
        .map_err(|error| error.to_string())
    }) {
        Ok(connector) => Ok(connector.clone()),
        Err(error) => bail!("initialize TLS client config: {error}"),
    }
}

pub(crate) fn proxy_url(value: &str) -> Result<Url> {
    let url = Url::parse(value).map_err(|_| anyhow::anyhow!("invalid HTTP proxy URL"))?;
    ensure!(
        matches!(url.scheme(), "http" | "https")
            && url.host_str().is_some()
            && url.path() == "/"
            && url.query().is_none()
            && url.fragment().is_none(),
        "proxy must be an HTTP or HTTPS proxy URL"
    );
    Ok(url)
}

pub(crate) async fn dial(url: &str, proxy: Option<&Url>) -> Result<Ws> {
    timeout(CONNECT_TIMEOUT, async {
        let url = Url::parse(url)?;
        let host = url.host_str().context("missing WebSocket host")?;
        ensure!(
            url.scheme() == "wss" && url.port_or_known_default() == Some(443),
            "invalid secure WebSocket URL"
        );
        let mut io: Box<dyn Io>;
        if let Some(proxy) = proxy {
            let proxy_host = proxy.host_str().context("missing proxy host")?;
            let stream = TcpStream::connect((
                proxy_host,
                proxy
                    .port_or_known_default()
                    .context("missing proxy port")?,
            ))
            .await
            .context("connect HTTP proxy")?;
            io = if proxy.scheme() == "https" {
                let server_name = rustls::pki_types::ServerName::try_from(
                    proxy_host.trim_matches(['[', ']']).to_string(),
                )?;
                Box::new(tls_connector()?.connect(server_name, stream).await?)
            } else {
                Box::new(stream)
            };
            let mut request = format!("CONNECT {host}:443 HTTP/1.1\r\nHost: {host}:443\r\n");
            if !proxy.username().is_empty() || proxy.password().is_some() {
                let username =
                    percent_encoding::percent_decode_str(proxy.username()).decode_utf8()?;
                let password = percent_encoding::percent_decode_str(proxy.password().unwrap_or(""))
                    .decode_utf8()?;
                request.push_str(&format!(
                    "Proxy-Authorization: Basic {}\r\n",
                    STANDARD.encode(format!("{username}:{password}"))
                ));
            }
            request.push_str("\r\n");
            io.write_all(request.as_bytes()).await?;
            let mut header = Vec::new();
            while !header.ends_with(b"\r\n\r\n") {
                ensure!(header.len() < 8192, "HTTP proxy response is too large");
                header.push(io.read_u8().await?);
            }
            let status = std::str::from_utf8(&header)?.lines().next().unwrap_or("");
            ensure!(
                status.split_whitespace().nth(1) == Some("200"),
                "HTTP proxy rejected CONNECT"
            );
        } else {
            io = Box::new(TcpStream::connect((host.trim_matches(['[', ']']), 443)).await?);
        }
        let server_name =
            rustls::pki_types::ServerName::try_from(host.trim_matches(['[', ']']).to_string())?;
        let tls_io: Box<dyn Io> = Box::new(tls_connector()?.connect(server_name, io).await?);
        tokio_tungstenite::client_async(url.as_str(), tls_io)
            .await
            .map(|(ws, _)| ws)
            .context("WebSocket handshake failed")
    })
    .await
    .context("WebSocket connection timed out")?
}

pub(crate) async fn write(ws: &mut Ws, frame: Value) -> Result<()> {
    timeout(
        CONNECT_TIMEOUT,
        ws.send(Message::Text(frame.to_string().into())),
    )
    .await
    .context("WebSocket write timed out")?
    .context("WebSocket write failed")
}

pub(crate) async fn read(ws: &mut Ws) -> Result<Value> {
    loop {
        match ws.next().await.context("WebSocket disconnected")?? {
            Message::Text(text) => {
                return serde_json::from_str(&text)
                    .map_err(|_| anyhow::anyhow!("invalid WebSocket frame"));
            }
            Message::Close(frame) => bail!(
                "WebSocket closed ({})",
                frame.map(|f| u16::from(f.code)).unwrap_or_default()
            ),
            Message::Ping(_) => ws.flush().await?,
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn proxy_is_http_connect_only() {
        assert!(proxy_url("http://127.0.0.1:7890").is_ok());
        assert!(proxy_url("https://alice:pass@proxy.example:8443").is_ok());
        assert!(proxy_url("socks5://localhost:1080").is_err());
        assert!(proxy_url("https://proxy.example/path").is_err());
    }
}
