use std::{
    collections::BTreeSet,
    net::IpAddr,
    path::PathBuf,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, ensure};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use dwo_connect_api::Grant;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use tokio::{
    sync::{Mutex, oneshot},
    time::Instant,
};
use tokio_util::sync::CancellationToken;

use super::Host;

/// Pairing invite QR/link TTL: 15 minutes (single-use).
const LIFETIME: Duration = Duration::from_secs(15 * 60);
/// Paired device token sliding idle expiration: 30 days without connection.
const DEVICE_IDLE_TTL_SECS: u64 = 30 * 24 * 60 * 60;
/// Avoid rewriting encrypted devices store more than once per hour on activity.
const TOUCH_PERSIST_INTERVAL_SECS: u64 = 60 * 60;
const MAX_DEVICES: usize = 64;

pub(super) struct Pairing {
    path: PathBuf,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    invite: Option<Invite>,
    pending: Option<Pending>,
    // Keep only the virtual link alive long enough to deliver the final
    // WebSocket frame. The invitation itself is already consumed.
    delivery: Option<(Instant, String)>,
    devices: Option<DeviceStore>,
}

#[derive(Clone, Deserialize, Serialize)]
struct DeviceStore {
    host_id: String,
    devices: Vec<Device>,
}

struct Invite {
    token: String,
    expires: Instant,
}

fn easy_key(token: &str) -> String {
    base64::engine::general_purpose::STANDARD.encode(
        Sha256::new()
            .chain_update(b"dwo/easytier/v1:")
            .chain_update(token)
            .finalize(),
    )
}

fn p2p(route: &str) -> bool {
    route.starts_with("iroh://") || route.starts_with("easytier://")
}

struct Pending {
    easy_key: String,
    id: String,
    name: String,
    expires: Instant,
    decision: oneshot::Sender<Option<String>>,
}

#[derive(Clone, Deserialize, Serialize)]
struct Device {
    id: String,
    name: String,
    token: String,
    #[serde(default)]
    last_used_at: u64,
    #[serde(default)]
    allow_terminal: bool,
    #[serde(skip)]
    revoked: CancellationToken,
}

impl Device {
    fn is_expired(&self, now: u64) -> bool {
        self.last_used_at > 0 && now.saturating_sub(self.last_used_at) >= DEVICE_IDLE_TTL_SECS
    }
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn new_token() -> Result<String> {
    let mut bytes = [0_u8; 32];
    getrandom::fill(&mut bytes).context("generate pairing credential")?;
    Ok(URL_SAFE_NO_PAD.encode(bytes))
}

fn matches_token(expected: &str, supplied: &str) -> bool {
    bool::from(expected.as_bytes().ct_eq(supplied.as_bytes()))
}

fn checked_device_name(name: &str) -> Result<&str> {
    let name = name.trim();
    ensure!(
        !name.is_empty() && name.chars().count() <= 64 && !name.chars().any(char::is_control),
        "invalid device name"
    );
    Ok(name)
}

impl Pairing {
    pub(super) fn new(path: PathBuf) -> Self {
        Self {
            path,
            state: Mutex::default(),
        }
    }

    async fn load_devices<'a>(&self, state: &'a mut State) -> Result<&'a mut DeviceStore> {
        if state.devices.is_none() {
            let devices = match tokio::fs::read(&self.path).await {
                Ok(bytes) => {
                    dwo_platform::atomic_file::restrict_private(&self.path)?;
                    serde_json::from_slice(&dwo_platform::secret::unprotect(&bytes)?)?
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                    let store = DeviceStore {
                        host_id: uuid::Uuid::new_v4().to_string(),
                        devices: Vec::new(),
                    };
                    self.save_devices(&store).await?;
                    store
                }
                Err(error) => return Err(error.into()),
            };
            state.devices = Some(devices);
        }
        Ok(state.devices.as_mut().expect("devices loaded"))
    }

    async fn prune_expired(&self, devices: &mut DeviceStore, now: u64) -> Result<()> {
        let before = devices.devices.len();
        devices.devices.retain(|device| {
            if device.is_expired(now) {
                device.revoked.cancel();
                false
            } else {
                true
            }
        });
        if devices.devices.len() != before {
            self.save_devices(devices).await?;
        }
        Ok(())
    }

    async fn save_devices(&self, devices: &DeviceStore) -> Result<()> {
        let bytes = dwo_platform::secret::protect(&serde_json::to_vec(devices)?)?;
        dwo_platform::atomic_file::write_private(&self.path, bytes).await?;
        Ok(())
    }
}

impl Host {
    /// Only scoped EasyTier credentials cross the helper pipe. Never send the
    /// underlying pairing tokens. The temporary grant survives the approval UI.
    pub async fn connect_grants(&self) -> Result<Vec<Grant>> {
        let mut state = self.pairing.state.lock().await;
        let now = now_unix_secs();
        let mut grants = self
            .pairing
            .load_devices(&mut state)
            .await?
            .devices
            .iter()
            .filter(|device| !device.is_expired(now))
            .map(|device| Grant {
                id: device.id.clone(),
                key: easy_key(&device.token),
                expires: (device.last_used_at + DEVICE_IDLE_TTL_SECS) as i64,
            })
            .collect::<Vec<_>>();
        let current = state
            .invite
            .as_ref()
            .map(|i| (i.expires, easy_key(&i.token)))
            .or_else(|| {
                state
                    .pending
                    .as_ref()
                    .map(|p| (p.expires, p.easy_key.clone()))
            })
            .or_else(|| state.delivery.clone());
        if let Some((deadline, key)) = current {
            let ttl = deadline.saturating_duration_since(Instant::now()).as_secs();
            if ttl > 0 {
                grants.push(Grant {
                    id: "invite".into(),
                    key,
                    expires: (now + ttl + 1) as i64,
                });
            }
        }
        Ok(grants)
    }

    async fn pairing_routes(&self) -> Result<Value> {
        let config = self.websocket_snapshot();
        let mut routes = Vec::new();
        let mut pin = None;
        if config.enabled && config.mode == dwo_agent_service::WebsocketMode::Lan {
            let interfaces = tokio::task::spawn_blocking(if_addrs::get_if_addrs).await?;
            let addresses: BTreeSet<_> = interfaces
                .unwrap_or_default()
                .into_iter()
                .filter_map(|interface| match interface.ip() {
                    IpAddr::V4(ip) if ip.is_private() => Some(ip),
                    _ => None,
                })
                .collect();
            if !addresses.is_empty() {
                pin = Some(self.lan_certificate_pin().await?);
                routes.extend(
                    addresses
                        .into_iter()
                        .take(4)
                        .map(|ip| format!("wss://{ip}:{}/", config.port)),
                );
            }
        }
        if config.public.enabled {
            routes.extend(self.public_endpoints().into_iter().take(4));
        }
        if routes.iter().any(|r| p2p(r)) {
            pin = Some(self.lan_certificate_pin().await?);
        }
        // A transient relay outage must not erase a previously paired address.
        let active_peers = config
            .public
            .channels
            .iter()
            .filter(|_| config.public.enabled)
            .filter_map(|id| dwo_connect_api::provider(id))
            .filter(|provider| matches!(*provider, "iroh" | "easytier"))
            .collect::<Vec<_>>();
        Ok(
            json!({"routes": routes, "lanPin": pin, "authoritative": true, "activePeers": active_peers}),
        )
    }

    pub(super) async fn dispatch_pairing(&self, method: &str, params: Value) -> Result<Value> {
        if method == "device.route.list" {
            return self.pairing_routes().await;
        }
        let mut event: Option<Value> = None;
        let response: Result<Value> = {
            let mut state = self.pairing.state.lock().await;
            if state
                .pending
                .as_ref()
                .is_some_and(|p| p.decision.is_closed() || p.expires <= Instant::now())
            {
                state.pending = None;
            }
            match method {
                "device.invite.add" => {
                    let config = self.websocket_snapshot();
                    let public_endpoints = if config.public.enabled {
                        self.public_endpoints()
                    } else {
                        Vec::new()
                    };
                    let public = public_endpoints.first().cloned();
                    let lan =
                        config.enabled && config.mode == dwo_agent_service::WebsocketMode::Lan;
                    ensure!(
                        lan || !public_endpoints.is_empty(),
                        "no reachable pairing endpoint"
                    );
                    ensure!(
                        state.pending.is_none(),
                        "a pairing request is already waiting"
                    );
                    let host_id = self.pairing.load_devices(&mut state).await?.host_id.clone();
                    let lan_pin = if lan || public_endpoints.iter().any(|r| p2p(r)) {
                        Some(self.lan_certificate_pin().await?)
                    } else {
                        None
                    };
                    let token = new_token()?;
                    state.delivery = None;
                    state.invite = Some(Invite {
                        token: token.clone(),
                        expires: Instant::now() + LIFETIME,
                    });
                    let mut structured_routes = Vec::new();
                    let mut route_urls = Vec::new();
                    if lan {
                        let interfaces =
                            tokio::task::spawn_blocking(if_addrs::get_if_addrs).await?;
                        let addresses: BTreeSet<_> = interfaces
                            .unwrap_or_default()
                            .into_iter()
                            .filter_map(|interface| match interface.ip() {
                                IpAddr::V4(ip) if ip.is_private() => Some(ip),
                                _ => None,
                            })
                            .collect();
                        for ip in addresses.into_iter().take(4) {
                            let url = format!("wss://{ip}:{}/", config.port);
                            structured_routes.push(json!({"url": url, "kind": "lan"}));
                            route_urls.push(url);
                        }
                    }
                    for url in public_endpoints.iter().take(4) {
                        let kind = if p2p(url) {
                            url.split(':').next().unwrap()
                        } else {
                            "wan"
                        };
                        structured_routes.push(json!({"url": url, "kind": kind}));
                        route_urls.push(url.clone());
                    }
                    let host_name = std::env::var("COMPUTERNAME")
                        .or_else(|_| std::env::var("HOSTNAME"))
                        .ok()
                        .map(|s| s.trim().to_string())
                        .filter(|s| {
                            checked_device_name(s).is_ok()
                                && !matches!(
                                    s.to_ascii_lowercase().as_str(),
                                    "localhost"
                                        | "unknown"
                                        | "(none)"
                                        | "ip6-localhost"
                                        | "127.0.0.1"
                                        | "0.0.0.0"
                                        | "::1"
                                )
                        })
                        .unwrap_or_else(|| "Dwo Host".to_string());
                    let expires_at = SystemTime::now()
                        .duration_since(UNIX_EPOCH)
                        .unwrap_or_default()
                        .as_millis() as u64
                        + LIFETIME.as_millis() as u64;
                    let invite_payload = serde_json::to_vec(&json!([
                        &host_id,
                        &host_name,
                        &token,
                        &route_urls,
                        expires_at,
                        &lan_pin,
                    ]))?;
                    let invite_link =
                        format!("dwo://pair/v2#{}", URL_SAFE_NO_PAD.encode(invite_payload));
                    event = Some(json!({"action":"invite"}));
                    Ok(json!({
                        "token": token,
                        "hostId": host_id,
                        "hostName": host_name,
                        "expiresIn": LIFETIME.as_secs(),
                        "expiresAt": expires_at,
                        "lanPort": lan.then_some(config.port),
                        "lanPin": lan_pin,
                        "publicEndpoint": public,
                        "publicEndpoints": public_endpoints,
                        "routes": structured_routes,
                        "inviteLink": invite_link,
                    }))
                }
                "device.pending.get" => Ok(
                    json!({"request": state.pending.as_ref().map(|p| json!({"id": p.id, "name": p.name}))}),
                ),
                "device.pending.set" => {
                    let id = params["id"]
                        .as_str()
                        .context("missing pairing request id")?;
                    let allow = params["allow"]
                        .as_bool()
                        .context("missing pairing decision")?;
                    ensure!(
                        state.pending.as_ref().is_some_and(|p| p.id == id),
                        "pairing request expired"
                    );
                    if !allow {
                        if let Some(pending) = state.pending.take() {
                            state.delivery = Some((
                                pending.expires.min(Instant::now() + Duration::from_secs(8)),
                                pending.easy_key,
                            ));
                            let _ = pending.decision.send(None);
                        }
                        event = Some(json!({"action": "denied", "id": id}));
                        Ok(json!({}))
                    } else {
                        let pending = state.pending.as_ref().expect("pending request checked");
                        let now = now_unix_secs();
                        let device = Device {
                            id: pending.id.clone(),
                            name: pending.name.clone(),
                            token: new_token()?,
                            allow_terminal: false,
                            last_used_at: now,
                            revoked: CancellationToken::new(),
                        };
                        let devices = self.pairing.load_devices(&mut state).await?;
                        self.pairing.prune_expired(devices, now).await?;
                        ensure!(
                            devices.devices.len() < MAX_DEVICES,
                            "authorized device list is full"
                        );
                        let mut updated = devices.clone();
                        updated.devices.push(device.clone());
                        self.pairing.save_devices(&updated).await?;
                        *devices = updated;
                        if let Some(pending) = state.pending.take() {
                            state.delivery = Some((
                                pending.expires.min(Instant::now() + Duration::from_secs(8)),
                                pending.easy_key,
                            ));
                            let _ = pending.decision.send(Some(device.token));
                        }
                        event = Some(json!({"action": "approved", "id": id}));
                        Ok(json!({}))
                    }
                }
                "device.list" => {
                    let now = now_unix_secs();
                    let devices = self.pairing.load_devices(&mut state).await?;
                    self.pairing.prune_expired(devices, now).await?;
                    Ok(json!({
                        "devices": devices.devices.iter().map(|d| json!({
                            "id": d.id,
                            "name": d.name,
                            "allowTerminal": d.allow_terminal,
                            "lastUsedAt": d.last_used_at,
                            "expiresAt": d.last_used_at.saturating_add(DEVICE_IDLE_TTL_SECS),
                        })).collect::<Vec<_>>()
                    }))
                }
                "device.del" => {
                    let id = params["id"].as_str().context("missing device id")?;
                    let devices = self.pairing.load_devices(&mut state).await?;
                    if let Some(index) = devices.devices.iter().position(|d| d.id == id) {
                        let mut updated = devices.clone();
                        let removed = updated.devices.remove(index);
                        self.pairing.save_devices(&updated).await?;
                        *devices = updated;
                        removed.revoked.cancel();
                        event = Some(json!({"action": "revoked", "id": id}));
                    }
                    Ok(json!({}))
                }
                "device.terminal.set" => {
                    let id = params["id"].as_str().context("missing device id")?;
                    let allow = params["allow"]
                        .as_bool()
                        .context("missing terminal permission")?;
                    let devices = self.pairing.load_devices(&mut state).await?;
                    let mut updated = devices.clone();
                    let device = updated
                        .devices
                        .iter_mut()
                        .find(|d| d.id == id)
                        .context("device not found")?;
                    let previous = device.revoked.clone();
                    device.allow_terminal = allow;
                    if !allow {
                        device.revoked = CancellationToken::new();
                    }
                    self.pairing.save_devices(&updated).await?;
                    *devices = updated;
                    if !allow {
                        // Drop existing PTYs even when the client isn't polling.
                        previous.cancel();
                    }
                    event = Some(json!({"action":"terminal", "id":id, "allow":allow}));
                    Ok(json!({"allowTerminal":allow}))
                }
                "device.set" => {
                    let id = params["id"].as_str().context("missing device id")?;
                    let name = checked_device_name(
                        params["name"].as_str().context("missing device name")?,
                    )?;
                    let devices = self.pairing.load_devices(&mut state).await?;
                    let index = devices
                        .devices
                        .iter()
                        .position(|d| d.id == id)
                        .context("device not found")?;
                    let mut updated = devices.clone();
                    updated.devices[index].name = name.to_owned();
                    self.pairing.save_devices(&updated).await?;
                    *devices = updated;
                    event = Some(json!({"action": "renamed", "id": id, "name": name}));
                    Ok(json!({"id": id, "name": name}))
                }
                _ => anyhow::bail!("unknown device method: {method}"),
            }
        };
        let response = response?;
        if let Some(payload) = event {
            self.events.publish("device.changed", payload).await;
        }
        Ok(response)
    }

    pub async fn device_terminal_allowed(&self, id: &str) -> Result<bool> {
        let mut state = self.pairing.state.lock().await;
        let devices = self.pairing.load_devices(&mut state).await?;
        Ok(devices.devices.iter().any(|device| {
            device.id == id
                && device.allow_terminal
                && !device.revoked.is_cancelled()
                && !device.is_expired(now_unix_secs())
        }))
    }

    pub async fn paired_credentials(&self) -> Result<Vec<(String, String, CancellationToken)>> {
        let mut state = self.pairing.state.lock().await;
        let now = now_unix_secs();
        let devices = self.pairing.load_devices(&mut state).await?;
        self.pairing.prune_expired(devices, now).await?;
        Ok(devices
            .devices
            .iter()
            .map(|d| (d.id.clone(), d.token.clone(), d.revoked.clone()))
            .collect())
    }

    pub async fn touch_paired_device(&self, id: &str) {
        let mut state = self.pairing.state.lock().await;
        let Ok(devices) = self.pairing.load_devices(&mut state).await else {
            return;
        };
        let now = now_unix_secs();
        let Some(device) = devices.devices.iter_mut().find(|d| d.id == id) else {
            return;
        };
        let prev = device.last_used_at;
        device.last_used_at = now;
        if now.saturating_sub(prev) >= TOUCH_PERSIST_INTERVAL_SECS {
            let _ = self.pairing.save_devices(devices).await;
        }
    }

    pub async fn begin_device_pairing(
        &self,
        token: &str,
        name: &str,
    ) -> Result<(oneshot::Receiver<Option<String>>, Instant)> {
        let name = checked_device_name(name)?.to_owned();
        let (reply, expires, pending_id) = {
            let mut state = self.pairing.state.lock().await;
            let invite = state
                .invite
                .as_ref()
                .context("invite expired or already used")?;
            ensure!(
                invite.expires > Instant::now() && matches_token(&invite.token, token),
                "invite expired or already used"
            );
            let expires = invite.expires;
            let (decision, reply) = oneshot::channel();
            let id = uuid::Uuid::new_v4().to_string();
            state.invite = None;
            state.pending = Some(Pending {
                easy_key: easy_key(token),
                id: id.clone(),
                name: name.clone(),
                expires,
                decision,
            });
            (reply, expires, id)
        };
        self.events
            .publish(
                "device.changed",
                json!({"action": "pending", "request": {"id": pending_id, "name": name}}),
            )
            .await;
        Ok((reply, expires))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn peer_only_pairing_issues_one_invite_and_rotates_credentials() -> Result<()> {
        use super::super::{TunnelState, tests::write_test_profile};
        let root = tempfile::tempdir()?;
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory()).await?;
        host.dispatch_tunnel(
            "tunnel.set",
            json!({"enabled":true,"channels":["builtin-easytier","builtin-iroh"]}),
        )
        .await?;
        assert_eq!(host.connect_seed().await?, host.connect_seed().await?);
        for scheme in ["easytier", "iroh"] {
            host.set_tunnel_state(
                format!("builtin-{scheme}"),
                TunnelState {
                    state: "connected".into(),
                    endpoint: Some(format!("{scheme}://{}/", "ab".repeat(32))),
                    ..Default::default()
                },
            );
        }
        let invite = host
            .dispatch_pairing("device.invite.add", json!({}))
            .await?;
        assert!(
            invite["inviteLink"]
                .as_str()
                .unwrap()
                .starts_with("dwo://pair/v2#")
        );
        assert_eq!(invite["lanPin"].as_str().unwrap().len(), 64);
        assert_eq!(invite["routes"][0]["kind"], "iroh");
        assert_eq!(invite["routes"][1]["kind"], "easytier");
        let token = invite["token"].as_str().unwrap();
        let grants = host.connect_grants().await?;
        assert_eq!(grants[0].key, easy_key(token));
        assert_ne!(grants[0].key, token);
        let (answer, _) = host.begin_device_pairing(token, "Phone").await?;
        assert!(host.begin_device_pairing(token, "Replay").await.is_err());
        let pending = host
            .dispatch_pairing("device.pending.get", json!({}))
            .await?;
        let id = pending["request"]["id"].as_str().unwrap();
        host.dispatch_pairing("device.pending.set", json!({"id":id,"allow":true}))
            .await?;
        let device = answer.await?.unwrap();
        let grants = host.connect_grants().await?;
        assert!(
            grants
                .iter()
                .any(|g| g.id == id && g.key == easy_key(&device))
        );
        host.dispatch_pairing("device.del", json!({"id":id}))
            .await?;
        assert!(host.connect_grants().await?.iter().all(|g| g.id != id));
        assert!(host.paired_credentials().await?.is_empty());
        Ok(())
    }

    #[tokio::test]
    async fn idle_devices_expire_after_ttl_and_legacy_devices_are_backfilled() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("devices.secret");
        let now = now_unix_secs();
        let store = DeviceStore {
            host_id: "host-1".into(),
            devices: vec![
                Device {
                    id: "stale".into(),
                    name: "Old Phone".into(),
                    token: "t1".into(),
                    last_used_at: now.saturating_sub(DEVICE_IDLE_TTL_SECS + 10),
                    allow_terminal: false,
                    revoked: CancellationToken::new(),
                },
                Device {
                    id: "fresh".into(),
                    name: "Active Phone".into(),
                    token: "t2".into(),
                    last_used_at: now.saturating_sub(60),
                    allow_terminal: false,
                    revoked: CancellationToken::new(),
                },
                Device {
                    id: "legacy".into(),
                    name: "Legacy Phone".into(),
                    token: "t3".into(),
                    last_used_at: 0,
                    allow_terminal: false,
                    revoked: CancellationToken::new(),
                },
            ],
        };
        let pairing = Pairing::new(path.clone());
        pairing.save_devices(&store).await.unwrap();
        crate::migrations::v4_pairing_backfill::backfill_path(&path)
            .await
            .unwrap();

        let mut state = State::default();
        let loaded = pairing.load_devices(&mut state).await.unwrap();
        pairing.prune_expired(loaded, now).await.unwrap();
        let ids: Vec<&str> = loaded.devices.iter().map(|d| d.id.as_str()).collect();
        assert_eq!(ids, vec!["fresh", "legacy"]);
        assert!(loaded.devices.iter().all(|d| d.last_used_at > 0));
    }
}
