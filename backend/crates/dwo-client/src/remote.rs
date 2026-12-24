use std::io;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context as TaskContext, Poll};

use anyhow::{Context, Result, ensure};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, Error as TlsError, SignatureScheme};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::TcpStream;
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

#[derive(Debug, Clone)]
pub struct RemoteConfig {
    pub url: String,
    pub token: String,
    /// Optional 64-hex SHA-256 fingerprint of the daemon's self-signed LAN TLS certificate.
    pub lan_pin: Option<String>,
}

impl RemoteConfig {
    pub fn validate(&self) -> Result<url::Url> {
        let parsed = url::Url::parse(self.url.trim()).context("parse remote WebSocket URL")?;
        ensure!(
            matches!(parsed.scheme(), "ws" | "wss"),
            "remote URL must use ws:// or wss://"
        );
        ensure!(
            parsed.host_str().is_some(),
            "remote URL must specify a host"
        );
        ensure!(
            !self.token.trim().is_empty(),
            "remote connection requires a bearer token"
        );
        if let Some(pin) = self.lan_pin.as_deref() {
            let trimmed = pin.trim();
            ensure!(
                trimmed.len() == 64 && trimmed.bytes().all(|b| b.is_ascii_hexdigit()),
                "lanPin must be a 64-character hex SHA-256 fingerprint"
            );
        }
        Ok(parsed)
    }
}

pub enum RemoteStream {
    Plain(TcpStream),
    Tls(Box<tokio_rustls::client::TlsStream<TcpStream>>),
}

impl AsyncRead for RemoteStream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut TaskContext<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        match self.get_mut() {
            Self::Plain(stream) => Pin::new(stream).poll_read(cx, buf),
            Self::Tls(stream) => Pin::new(stream.as_mut()).poll_read(cx, buf),
        }
    }
}

impl AsyncWrite for RemoteStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut TaskContext<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        match self.get_mut() {
            Self::Plain(stream) => Pin::new(stream).poll_write(cx, buf),
            Self::Tls(stream) => Pin::new(stream.as_mut()).poll_write(cx, buf),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut TaskContext<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            Self::Plain(stream) => Pin::new(stream).poll_flush(cx),
            Self::Tls(stream) => Pin::new(stream.as_mut()).poll_flush(cx),
        }
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut TaskContext<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            Self::Plain(stream) => Pin::new(stream).poll_shutdown(cx),
            Self::Tls(stream) => Pin::new(stream.as_mut()).poll_shutdown(cx),
        }
    }
}

pub type RemoteWsStream = WebSocketStream<RemoteStream>;

pub async fn connect_websocket(config: &RemoteConfig) -> Result<RemoteWsStream> {
    let parsed = config.validate()?;
    let host = parsed
        .host_str()
        .context("remote URL must specify a host")?;
    let port = parsed
        .port_or_known_default()
        .context("remote URL must specify a port")?;
    let mut request = parsed
        .as_str()
        .into_client_request()
        .context("build WebSocket handshake request")?;
    request.headers_mut().insert(
        "authorization",
        format!("Bearer {}", config.token.trim())
            .parse()
            .context("invalid bearer token header")?,
    );

    let clean_host = host.trim_matches(['[', ']']);
    let tcp = TcpStream::connect((clean_host, port))
        .await
        .with_context(|| format!("connect remote WebSocket {parsed}"))?;
    let stream = if parsed.scheme() == "wss" {
        let tls_config = build_tls_config(config.lan_pin.as_deref())?;
        let server_name = ServerName::try_from(clean_host.to_string())
            .context("invalid TLS server name for remote WebSocket")?;
        let tls = tokio_rustls::TlsConnector::from(Arc::new(tls_config))
            .connect(server_name, tcp)
            .await
            .with_context(|| format!("TLS handshake for remote WebSocket {parsed}"))?;
        RemoteStream::Tls(Box::new(tls))
    } else {
        RemoteStream::Plain(tcp)
    };

    let (ws, _response) = tokio_tungstenite::client_async(request, stream)
        .await
        .with_context(|| format!("connect remote WebSocket {parsed}"))?;
    Ok(ws)
}

fn build_tls_config(lan_pin: Option<&str>) -> Result<ClientConfig> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let _ = rustls::crypto::ring::default_provider().install_default();
    let builder = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .context("configure rustls protocol versions")?;
    if let Some(pin) = lan_pin {
        let verifier = Arc::new(PinnedCertVerifier {
            expected_sha256_hex: pin.trim().to_ascii_lowercase(),
        });
        Ok(builder
            .dangerous()
            .with_custom_certificate_verifier(verifier)
            .with_no_client_auth())
    } else {
        let roots =
            rustls::RootCertStore::from_iter(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
        Ok(builder.with_root_certificates(roots).with_no_client_auth())
    }
}

#[derive(Debug)]
struct PinnedCertVerifier {
    expected_sha256_hex: String,
}

impl ServerCertVerifier for PinnedCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, TlsError> {
        let digest = Sha256::digest(end_entity.as_ref());
        let actual = digest
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        if actual == self.expected_sha256_hex {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(TlsError::General(format!(
                "LAN TLS certificate fingerprint mismatch: expected {}, got {actual}",
                self.expected_sha256_hex
            )))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &rustls::crypto::ring::default_provider().signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &rustls::crypto::ring::default_provider().signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        rustls::crypto::ring::default_provider()
            .signature_verification_algorithms
            .supported_schemes()
    }
}
