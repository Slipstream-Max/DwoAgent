use std::collections::BTreeMap;
use std::sync::Arc;

use anyhow::{Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::Host;

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TunnelState {
    pub state: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub endpoint: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TunnelSettings {
    enabled: bool,
    channels: Vec<String>,
}

impl Host {
    pub fn tunnel_states_snapshot(&self) -> BTreeMap<String, TunnelState> {
        self.tunnel_states
            .read()
            .expect("tunnel states lock poisoned")
            .clone()
    }

    pub fn public_endpoints(&self) -> Vec<String> {
        let states = self
            .tunnel_states
            .read()
            .expect("tunnel states lock poisoned");
        connected_endpoints(&states)
    }

    pub fn set_tunnel_state(&self, channel_id: String, state: TunnelState) {
        let (changed, endpoints_changed, next_endpoints, snapshot) = {
            let mut map = self
                .tunnel_states
                .write()
                .expect("tunnel states lock poisoned");
            let prev_eps: Vec<String> = connected_endpoints(&map);
            let changed = map.get(&channel_id) != Some(&state);
            if changed {
                map.insert(channel_id, state);
            }
            let next_eps = connected_endpoints(&map);
            (changed, prev_eps != next_eps, next_eps, map.clone())
        };
        if changed {
            self.broadcast_tunnel_state(snapshot, endpoints_changed, next_endpoints);
        }
    }

    pub fn retain_tunnel_states(&self, active_ids: &[String]) {
        let (changed, endpoints_changed, next_endpoints, snapshot) = {
            let mut map = self
                .tunnel_states
                .write()
                .expect("tunnel states lock poisoned");
            let prev_eps = connected_endpoints(&map);
            let before = map.len();
            map.retain(|id, _| active_ids.contains(id));
            let next_eps = connected_endpoints(&map);
            (
                map.len() != before,
                prev_eps != next_eps,
                next_eps,
                map.clone(),
            )
        };
        if changed {
            self.broadcast_tunnel_state(snapshot, endpoints_changed, next_endpoints);
        }
    }

    fn broadcast_tunnel_state(
        &self,
        tunnels: BTreeMap<String, TunnelState>,
        endpoints_changed: bool,
        endpoints: Vec<String>,
    ) {
        let events = self.events.clone();
        let cfg = self.websocket_snapshot().public;
        let payload = json!({
            "reason": "status",
            "enabled": cfg.enabled,
            "channels": cfg.channels,
            "tunnels": tunnels,
            "publicEndpoint": endpoints.first().cloned(),
            "publicEndpoints": endpoints,
        });
        let ws_status = endpoints_changed.then(|| self.websocket_status_value());
        tokio::spawn(async move {
            events.publish("tunnel.changed", payload).await;
            if let Some(ws_status) = ws_status {
                events.publish("websocket.changed", ws_status).await;
            }
        });
    }

    pub(crate) async fn dispatch_tunnel(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "tunnel.list" => Ok(self.tunnel_list()),
            "tunnel.set" => self.tunnel_set(serde_json::from_value(params)?).await,
            other => bail!("unknown RPC method: {other}"),
        }
    }

    fn tunnel_list(&self) -> Value {
        let available = dwo_connect_api::binary().is_ok_and(|path| path.is_file());
        let builtins = dwo_connect_api::PROVIDERS.map(|id| {
            let name = match id {
                "iroh" => "Iroh",
                "easytier" => "EasyTier",
                "opentunnel" => "OpenTunnel",
                _ => id,
            };
            json!({"id": format!("builtin-{id}"), "name": name, "runtimeAvailable": available})
        });
        let cfg = self.websocket_snapshot().public;
        json!({
            "builtins": builtins,
            "enabled": cfg.enabled,
            "activeChannels": cfg.channels,
            "statuses": self.tunnel_states_snapshot(),
        })
    }

    async fn tunnel_set(self: &Arc<Self>, settings: TunnelSettings) -> Result<Value> {
        let mut channels = Vec::new();
        for id in settings.channels {
            ensure!(
                dwo_connect_api::provider(&id).is_some(),
                "unknown connection channel"
            );
            if !channels.contains(&id) {
                channels.push(id);
            }
        }
        self.edit_profile(|profile| {
            profile.websocket.public.enabled = settings.enabled && !channels.is_empty();
            profile.websocket.public.channels = channels.clone();
            Ok(())
        })
        .await?;

        let cfg = self.websocket_snapshot().public;
        let endpoints = self.public_endpoints();
        self.events
            .publish(
                "tunnel.changed",
                json!({
                    "reason": "config",
                    "enabled": cfg.enabled,
                    "channels": cfg.channels,
                    "tunnels": self.tunnel_states_snapshot(),
                    "publicEndpoint": endpoints.first(),
                    "publicEndpoints": endpoints,
                }),
            )
            .await;
        Ok(json!({"enabled": cfg.enabled, "channels": cfg.channels}))
    }
}

fn connected_endpoints(map: &BTreeMap<String, TunnelState>) -> Vec<String> {
    let mut eps = Vec::new();
    for state in map.values() {
        if state.state == "connected"
            && let Some(ep) = &state.endpoint
            && !eps.contains(ep)
        {
            eps.push(ep.clone());
        }
    }
    eps.sort_by_key(|endpoint| match endpoint.split_once("://") {
        Some(("iroh", _)) => 0,
        Some(("easytier", _)) => 1,
        _ => 2,
    });
    eps
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn tunnel_settings_accept_only_builtins() -> Result<()> {
        let root = tempfile::tempdir()?;
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory()).await?;
        let list = host.dispatch_tunnel("tunnel.list", json!({})).await?;
        assert_eq!(list["builtins"].as_array().unwrap().len(), 3);
        assert_eq!(list["builtins"][2]["id"], "builtin-opentunnel");
        assert!(list.get("plugins").is_none());
        assert!(list.get("tunnelsDir").is_none());
        assert!(!root.path().join("config/tunnels").exists());
        for method in ["tunnel.test", "tunnel.trust"] {
            assert!(host.dispatch_tunnel(method, json!({})).await.is_err());
        }

        let enabled = json!({"enabled":true,"channels":["builtin-iroh","builtin-iroh"]});
        host.dispatch_tunnel("tunnel.set", enabled).await?;
        for invalid in [
            json!({"enabled":true,"channels":["builtin-easytier","opentunnel"]}),
            json!({"enabled":true,"channels":["builtin-unknown"]}),
            json!({"enabled":true,"plugins":["cloudflare"]}),
        ] {
            assert!(host.dispatch_tunnel("tunnel.set", invalid).await.is_err());
            assert_eq!(
                host.tunnel_list()["activeChannels"],
                json!(["builtin-iroh"])
            );
        }
        let off = json!({"enabled":true,"channels":[]});
        host.dispatch_tunnel("tunnel.set", off).await?;
        assert_eq!(host.tunnel_list()["enabled"], false);
        host.shutdown().await;
        Ok(())
    }
}
