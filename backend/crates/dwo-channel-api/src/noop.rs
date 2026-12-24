use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;

use anyhow::{Result, bail, ensure};
use async_trait::async_trait;
use serde_json::Value;

use crate::traits::{
    ChannelBundle, ChannelControl, ChannelFactory, ChannelGatewayApi, ChannelHost,
};
use crate::types::{
    ChannelAccount, ChannelBindingProgress, ChannelKind, ChannelPollParams, ChannelSummary,
};

/// No-op channel factory for tests and host builds that do not need the six
/// platform SDK implementations from `dwo-channels`.
pub struct NoopChannelFactory;

/// Returns a shared [`NoopChannelFactory`] that satisfies [`ChannelFactory`]
/// without pulling in any channel SDKs or opening network connections.
pub fn noop_factory() -> Arc<dyn ChannelFactory> {
    Arc::new(NoopChannelFactory)
}

struct NoopChannelControl;
struct NoopChannelGateway;

#[async_trait]
impl ChannelFactory for NoopChannelFactory {
    async fn create(
        &self,
        _profile_root: &Path,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<ChannelBundle> {
        let gateway = NoopChannelGateway;
        gateway.validate_config(channels)?;
        Ok(ChannelBundle {
            control: Arc::new(NoopChannelControl),
            gateway: Arc::new(gateway),
        })
    }
}

#[async_trait]
impl ChannelControl for NoopChannelControl {
    async fn list(&self) -> Result<Vec<ChannelSummary>> {
        Ok(ChannelKind::ALL
            .into_iter()
            .map(|channel| ChannelSummary {
                name: channel.as_str().to_string(),
                enabled: false,
                connected: false,
                credentials_configured: false,
                accounts: Vec::new(),
            })
            .collect())
    }

    async fn summary(&self, channel: ChannelKind) -> Result<ChannelSummary> {
        Ok(ChannelSummary {
            name: channel.as_str().to_string(),
            enabled: false,
            connected: false,
            credentials_configured: false,
            accounts: Vec::new(),
        })
    }

    async fn find_account(&self, account_ref: &str) -> Result<(ChannelKind, ChannelAccount)> {
        bail!("channel account not found: {account_ref}")
    }

    async fn rename_account(
        &self,
        channel: ChannelKind,
        _account_id: &str,
        _name: &str,
    ) -> Result<()> {
        bail!("channel '{}' has no bound accounts", channel.as_str())
    }

    async fn set_notify(
        &self,
        channel: ChannelKind,
        _account_id: &str,
        _notify: bool,
    ) -> Result<()> {
        bail!("channel '{}' has no bound accounts", channel.as_str())
    }

    async fn set_enabled(
        &self,
        channel: ChannelKind,
        _account_id: &str,
        _enabled: bool,
    ) -> Result<()> {
        bail!("channel '{}' has no bound accounts", channel.as_str())
    }

    async fn bound_target(
        &self,
        channel: ChannelKind,
        _account_id: Option<&str>,
    ) -> Result<(String, String)> {
        bail!("channel '{}' has no bound accounts", channel.as_str())
    }
}

#[async_trait]
impl ChannelGatewayApi for NoopChannelGateway {
    async fn begin_bind(&self, channel: ChannelKind, _host: Arc<dyn ChannelHost>) -> Result<Value> {
        bail!("channel '{}' adapter is not enabled", channel.as_str())
    }

    async fn poll_bind(
        self: Arc<Self>,
        channel: ChannelKind,
        _host: Arc<dyn ChannelHost>,
        _params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        bail!("channel '{}' adapter is not enabled", channel.as_str())
    }

    async fn cancel_bind(&self, _channel: ChannelKind, _binding_id: &str) -> Result<()> {
        Ok(())
    }

    async fn unbind(&self, _channel: ChannelKind, _host: Arc<dyn ChannelHost>) -> Result<bool> {
        Ok(false)
    }

    async fn unbind_account(&self, _channel: ChannelKind, _account_id: &str) -> Result<bool> {
        Ok(false)
    }

    async fn set_account_enabled(
        self: Arc<Self>,
        channel: ChannelKind,
        _account_id: &str,
        _enabled: bool,
        _host: Arc<dyn ChannelHost>,
    ) -> Result<()> {
        bail!("channel '{}' has no bound accounts", channel.as_str())
    }

    async fn save_token(&self, _channel: ChannelKind, _token: &str) -> Result<()> {
        Ok(())
    }

    async fn save_feishu_credentials(&self, _app_id: &str, _app_secret: &str) -> Result<()> {
        Ok(())
    }

    async fn start_all(self: Arc<Self>, _host: Arc<dyn ChannelHost>) {}

    fn validate_config(&self, channels: &BTreeMap<String, serde_json::Value>) -> Result<()> {
        for (name, value) in channels {
            ensure!(
                ChannelKind::parse(name).is_some(),
                "unknown channel: {name}"
            );
            if !value.is_object() {
                ensure!(
                    value.is_null(),
                    "channel '{name}' configuration must be a mapping"
                );
            }
        }
        Ok(())
    }

    async fn apply_config(
        self: Arc<Self>,
        _host: Arc<dyn ChannelHost>,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<()> {
        self.validate_config(channels)
    }

    async fn stop_all(&self) {}

    async fn send_message(
        &self,
        channel: ChannelKind,
        _account_id: Option<&str>,
        _text: &str,
    ) -> Result<()> {
        bail!("channel '{}' is not running", channel.as_str())
    }

    async fn send_file(
        &self,
        channel: ChannelKind,
        _account_id: Option<&str>,
        _path: &Path,
    ) -> Result<()> {
        bail!("channel '{}' is not running", channel.as_str())
    }
}
