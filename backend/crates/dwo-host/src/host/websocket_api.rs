use std::sync::Arc;
use std::sync::atomic::Ordering;

use anyhow::{Context, Result, ensure};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use dwo_agent_service::{WebsocketConfig, WebsocketMode};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use super::Host;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WebsocketRuntime {
    pub config: WebsocketConfig,
    pub token: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct WebsocketSecret {
    token: String,
}

#[derive(Serialize, Deserialize)]
pub(super) struct LanCertificate {
    certificate: Vec<u8>,
    key: Vec<u8>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct WebsocketSetParam {
    pub enabled: Option<bool>,
    pub port: Option<u16>,
    pub mode: Option<WebsocketMode>,
}

impl WebsocketSecret {
    fn validate(&self) -> Result<()> {
        ensure!(!self.token.trim().is_empty(), "websocket token is empty");
        Ok(())
    }
}

impl Host {
    async fn lan_certificate(&self) -> Result<&LanCertificate> {
        self.lan_certificate
            .get_or_try_init(|| async {
                let path = self.profile_root.join("secrets/websocket-lan.secret");
                match tokio::fs::read(&path).await {
                    Ok(bytes) => {
                        dwo_platform::atomic_file::restrict_private(&path)?;
                        Ok(serde_json::from_slice(&dwo_platform::secret::unprotect(
                            &bytes,
                        )?)?)
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                        let generated =
                            rcgen::generate_simple_self_signed(vec!["dwo.local".into()])?;
                        let value = LanCertificate {
                            certificate: generated.cert.der().to_vec(),
                            key: generated.signing_key.serialize_der(),
                        };
                        let encrypted =
                            dwo_platform::secret::protect(&serde_json::to_vec(&value)?)?;
                        dwo_platform::atomic_file::write_private(&path, encrypted).await?;
                        Ok(value)
                    }
                    Err(error) => Err(error.into()),
                }
            })
            .await
    }

    /// Independent persisted random identity, stored with the other encrypted profile secrets.
    pub async fn connect_seed(&self) -> Result<[u8; 32]> {
        let path = self.tunnel_storage().join("connect.secret");
        match tokio::fs::read(&path).await {
            Ok(bytes) => {
                dwo_platform::atomic_file::restrict_private(&path)?;
                dwo_platform::secret::unprotect(&bytes)?
                    .try_into()
                    .map_err(|_| anyhow::anyhow!("invalid connect identity"))
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                let mut seed = [0u8; 32];
                getrandom::fill(&mut seed).map_err(|e| anyhow::anyhow!("{e}"))?;
                let envelope = dwo_platform::secret::protect(&seed)?;
                dwo_platform::atomic_file::write_private(&path, envelope).await?;
                Ok(seed)
            }
            Err(err) => Err(err.into()),
        }
    }

    pub async fn lan_tls_config(&self) -> Result<rustls::ServerConfig> {
        let stored = self.lan_certificate().await?;
        Ok(rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(
            vec![stored.certificate.clone().into()],
            rustls::pki_types::PrivatePkcs8KeyDer::from(stored.key.clone()).into(),
        )?)
    }

    pub(super) async fn lan_certificate_pin(&self) -> Result<String> {
        Ok(format!(
            "{:x}",
            Sha256::digest(&self.lan_certificate().await?.certificate)
        ))
    }

    pub(crate) async fn dispatch_websocket(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "websocket.get" => Ok(self.websocket_status_value()),
            "websocket.set" => {
                let params: WebsocketSetParam = serde_json::from_value(params)?;
                self.websocket_set(params).await
            }
            "websocket.token.get" => self.websocket_token().await,
            "websocket.token.reset" => self.websocket_reset_token().await,
            other => anyhow::bail!("unknown RPC method: {other}"),
        }
    }

    pub fn websocket_snapshot(&self) -> WebsocketConfig {
        self.profile.read().config.websocket.clone()
    }

    pub fn set_websocket_running(&self, running: bool) {
        self.websocket_running.store(running, Ordering::Release);
    }

    pub fn tunnel_storage(&self) -> std::path::PathBuf {
        self.profile_root.join("secrets/tunnels")
    }

    pub async fn websocket_runtime(&self) -> Result<WebsocketRuntime> {
        let secret = self.ensure_websocket_secret().await?;
        Ok(WebsocketRuntime {
            config: self.websocket_snapshot(),
            token: secret.token,
        })
    }

    pub fn websocket_status_value(&self) -> Value {
        let config = self.websocket_snapshot();
        let endpoints = self.public_endpoints();
        json!({
            "enabled": config.enabled,
            "running": self.websocket_running.load(Ordering::Acquire),
            "port": config.port,
            "mode": config.mode,
            "lan": config.mode == WebsocketMode::Lan,
            "public": {
                "enabled": config.public.enabled,
                "channels": config.public.channels,
            },
            "publicEndpoint": endpoints.first().cloned(),
            "publicEndpoints": endpoints,
            "tunnels": self.tunnel_states_snapshot(),
            "path": "/",
            "authentication": "token",
        })
    }

    pub(crate) async fn websocket_set(
        self: &Arc<Self>,
        params: WebsocketSetParam,
    ) -> Result<Value> {
        ensure!(
            params.enabled.is_some() || params.port.is_some() || params.mode.is_some(),
            "websocket.set requires at least one of enabled, port, or mode"
        );
        if let Some(port) = params.port {
            ensure!(port > 0, "websocket port must be between 1 and 65535");
        }
        self.edit_profile(|profile| {
            if let Some(enabled) = params.enabled {
                profile.websocket.enabled = enabled;
            }
            if let Some(port) = params.port {
                profile.websocket.port = port;
            }
            if let Some(mode) = params.mode {
                profile.websocket.mode = mode;
            }
            Ok(())
        })
        .await?;
        Ok(self.websocket_status_value())
    }

    pub async fn websocket_token(&self) -> Result<Value> {
        let runtime = self.websocket_runtime().await?;
        Ok(json!({
            "token": runtime.token,
            "port": runtime.config.port,
            "mode": runtime.config.mode,
            "path": "/",
        }))
    }

    pub async fn websocket_reset_token(&self) -> Result<Value> {
        let secret = new_secret()?;
        self.write_websocket_secret(&secret).await?;
        let mut status = self.websocket_status_value();
        if let Some(obj) = status.as_object_mut() {
            obj.insert("tokenReset".into(), Value::Bool(true));
        }
        self.events.publish("websocket.changed", status).await;
        Ok(json!({
            "token": secret.token,
            "reset": true,
        }))
    }

    async fn ensure_websocket_secret(&self) -> Result<WebsocketSecret> {
        let path = self.websocket_secret_path();
        if path.is_file() {
            dwo_platform::atomic_file::restrict_private(&path)?;
            let envelope = tokio::fs::read(&path)
                .await
                .with_context(|| format!("read {}", path.display()))?;
            let source = dwo_platform::secret::unprotect(&envelope)
                .with_context(|| format!("decrypt {}", path.display()))?;
            let secret: WebsocketSecret = serde_saphyr::from_slice(&source)
                .with_context(|| format!("parse {}", path.display()))?;
            secret.validate()?;
            return Ok(secret);
        }
        let secret = new_secret()?;
        self.write_websocket_secret(&secret).await?;
        Ok(secret)
    }

    async fn write_websocket_secret(&self, secret: &WebsocketSecret) -> Result<()> {
        let path = self.websocket_secret_path();
        let source = serde_saphyr::to_string(secret)?.into_bytes();
        let protected = dwo_platform::secret::protect(&source)?;
        dwo_platform::atomic_file::write_private(&path, protected).await?;
        Ok(())
    }

    fn websocket_secret_path(&self) -> std::path::PathBuf {
        self.profile_root.join("secrets/websocket.secret")
    }
}

fn new_secret() -> Result<WebsocketSecret> {
    let token = || -> Result<String> {
        let mut bytes = [0_u8; 32];
        getrandom::fill(&mut bytes).context("generate WebSocket token")?;
        Ok(URL_SAFE_NO_PAD.encode(bytes))
    };
    Ok(WebsocketSecret { token: token()? })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn websocket_mode_and_port_round_trip_and_invalid_updates_leave_files_unchanged() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        assert_eq!(host.websocket_status_value()["port"], 7878);
        let changed = host
            .handle_method("websocket.set", json!({"mode": "local", "port": 9001}))
            .await
            .unwrap();
        assert_eq!(changed["enabled"], false);
        assert_eq!(changed["mode"], "local");
        assert_eq!(changed["port"], 9001);
        assert_eq!(host.websocket_status_value()["mode"], "local");
        let token = host.websocket_token().await.unwrap();
        assert_eq!(token["port"], 9001);
        assert!(token.get("url").is_none() && token.get("bind").is_none());
        let changed = host
            .handle_method("websocket.set", json!({"mode": "lan"}))
            .await
            .unwrap();
        assert_eq!(changed["mode"], "lan");
        assert_eq!(host.websocket_status_value()["mode"], "lan");
        let source = std::fs::read_to_string(&path).unwrap();
        for update in [
            json!({"port": 0}),
            json!({"port": 65536}),
            json!({"mode": "public"}),
            json!({"tls": {"certPath": "cert.pem", "keyPath": "key.pem"}}),
            json!({"url": "127.0.0.1:9002"}),
            json!({}),
        ] {
            assert!(host.handle_method("websocket.set", update).await.is_err());
            assert_eq!(std::fs::read_to_string(&path).unwrap(), source);
            assert_eq!(host.websocket_snapshot().port, 9001);
        }
        host.shutdown().await;
        let restarted = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        assert_eq!(restarted.websocket_snapshot().port, 9001);
        assert_eq!(restarted.websocket_snapshot().mode, WebsocketMode::Lan);
        restarted.shutdown().await;
    }
}
