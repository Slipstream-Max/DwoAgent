use anyhow::{Context, Result};
use serde::Deserialize;
use serde_json::{Value, json};

use super::Host;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct DaemonSetParam {
    #[serde(default)]
    pub(crate) autostart: Option<bool>,
    #[serde(default)]
    pub(crate) power_policy: Option<bool>,
}

impl Host {
    pub(crate) async fn daemon_get(&self) -> Result<Value> {
        let session_count = self.session_count().await?;
        let channels = self.channels().list().await?.len();
        let schedule_entries = self.schedule.entry_count().await;
        let autostart = dwo_platform::autostart::is_enabled(&self.profile_root);
        let power = dwo_platform::power_policy::status(&self.profile_root)?;
        Ok(json!({
            "healthy": true,
            "version": env!("CARGO_PKG_VERSION"),
            "build": option_env!("DWO_BUILD_ID").unwrap_or("dev"),
            "protocol": dwo_protocol::capabilities().protocol_version,
            "profileRoot": self.profile_root,
            "sessions": session_count,
            "channels": channels,
            "scheduleEntries": schedule_entries,
            "autostart": autostart,
            "powerPolicy": power,
        }))
    }

    pub(crate) async fn daemon_set(&self, params: DaemonSetParam) -> Result<Value> {
        anyhow::ensure!(
            params.autostart.is_some() || params.power_policy.is_some(),
            "daemon.set requires autostart or powerPolicy"
        );
        if let Some(enabled) = params.autostart {
            let profile = self.profile_root.clone();
            tokio::task::spawn_blocking(move || {
                if enabled {
                    // The host is already running in-process, so pass daemon_running=true
                    // on Unix service managers to avoid conflicting with our instance lock.
                    dwo_platform::autostart::enable_for_current_exe(&profile, false, true)
                } else {
                    dwo_platform::autostart::disable()
                }
            })
            .await
            .context("join daemon autostart update")??;
        }
        if let Some(enabled) = params.power_policy {
            let profile = self.profile_root.clone();
            tokio::task::spawn_blocking(move || dwo_platform::power_policy::set(&profile, enabled))
                .await
                .context("join daemon power policy")??;
        }
        let state = self.daemon_get().await?;
        self.events.publish("daemon.changed", state.clone()).await;
        Ok(state)
    }

    #[cfg(test)]
    pub(crate) async fn publish_daemon_changed(&self) {
        match self.daemon_get().await {
            Ok(state) => {
                self.events.publish("daemon.changed", state).await;
            }
            Err(error) => {
                tracing::warn!(
                    event = "daemon.get_failed",
                    error = %format!("{error:#}"),
                    "read daemon status after change failed"
                );
            }
        }
    }
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[tokio::test]
    async fn daemon_get_is_broadcast_as_daemon_changed() {
        let root = tempfile::tempdir().unwrap();
        let path = crate::host::tests::write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let cursor = host.events.cursor().await;

        host.publish_daemon_changed().await;

        let events = host
            .events
            .read(Some(cursor), 10, Some("daemon.changed"))
            .await
            .events;
        assert_eq!(events.len(), 1);
        let params = &events[0].params;
        assert_eq!(params["healthy"], true);
        assert!(params["profileRoot"].is_string());
        assert!(params["autostart"].is_boolean());
        assert_eq!(params["powerPolicy"]["enabled"], false);
        assert_eq!(params["powerPolicy"]["supported"], true);
        host.shutdown().await;
    }
}
