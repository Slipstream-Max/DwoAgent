//! EasyTier in process, with its user-space TCP stack. No system TUN,
//! routes, DNS changes, exit node, subnet or local SOCKS proxy.
use anyhow::{Context, Result};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use easytier::instance::factory::{NativeCoreInstance, create_native_instance};
use easytier::proto::{
    acl::{Acl, AclV1, Action, Chain, ChainType, Protocol, Rule},
    common::SecureModeConfig,
};
use easytier_core::config::{
    normalize_secure_mode_config,
    toml::{ConfigLoader, NetworkIdentity, PeerConfig, TomlConfig},
};
use std::{net::SocketAddr, sync::Arc, time::Duration};
use tokio::net::TcpStream;

// Shared rendezvous nodes, never addresses supplied by a scanned link.
// Both clients use the same list. Do not depend on the retired public.easytier.top.
const PEERS: &[&str] = &[
    "tcp://easytier-us.slarker.me:11010",
    "tcp://dreamlife.indevs.in:11010",
];
const HOST: &str = "10.222.0.1";
const PORT: u16 = 7878;

pub fn decode(key: &str) -> Result<[u8; 32]> {
    STANDARD
        .decode(key)?
        .try_into()
        .ok()
        .context("invalid EasyTier key")
}

fn config(
    id: &str,
    key: [u8; 32],
    network_secret: Option<String>,
    peers: &[&str],
) -> Result<TomlConfig> {
    let is_host = network_secret.is_some();
    let config = TomlConfig::default();
    let mut flags = config.get_flags();
    flags.no_tun = true;
    flags.use_smoltcp = true;
    flags.enable_ipv6 = false;
    flags.disable_upnp = true;
    flags.private_mode = true;
    flags.multi_thread = false;
    flags.bind_device = false;
    flags.disable_relay_data = true;
    flags.relay_network_whitelist = String::new();
    flags.disable_tcp_hole_punching = true;
    config.set_flags(flags);
    let name = format!("dwo-{id}");
    let identity = match network_secret {
        Some(secret) => NetworkIdentity::new(name, secret),
        None => NetworkIdentity::new_credential(name),
    };
    config.set_hostname(Some("dwo".into()));
    config.set_network_identity(identity);
    config.set_secure_mode(Some(normalize_secure_mode_config(SecureModeConfig {
        enabled: true,
        local_private_key: Some(STANDARD.encode(key)),
        local_public_key: None,
    })?));
    let addr = if is_host {
        HOST.to_string()
    } else {
        let n = rand::random::<u16>() % 65000 + 2;
        format!("10.222.{}.{}", n / 256, n % 256)
    };
    config.set_ipv4(Some(format!("{addr}/16").parse()?));
    // Ephemeral EasyTier transport only. NAT traversal needs an advertised
    // endpoint even when a shared node limits forwarding to rendezvous RPCs.
    config.set_listeners(vec!["udp://0.0.0.0:0".parse()?]);
    config.set_peers(
        peers
            .iter()
            .map(|uri| {
                Ok(PeerConfig {
                    uri: uri.parse()?,
                    peer_public_key: None,
                })
            })
            .collect::<Result<Vec<_>>>()?,
    );
    let mut rule = Rule {
        name: "Dwo WSS".into(),
        enabled: true,
        priority: 1,
        protocol: Protocol::Tcp as i32,
        action: Action::Allow as i32,
        ..Default::default()
    };
    if is_host {
        rule.ports = vec![PORT.to_string()];
    } else {
        rule.source_ips = vec![format!("{HOST}/32")];
        rule.source_ports = vec![PORT.to_string()];
    }
    config.set_acl(Some(Acl {
        acl_v1: Some(AclV1 {
            chains: vec![Chain {
                name: "Dwo only".into(),
                chain_type: ChainType::Inbound as i32,
                enabled: true,
                rules: vec![rule],
                default_action: Action::Drop as i32,
                ..Default::default()
            }],
            ..Default::default()
        }),
    }));
    Ok(config)
}

async fn connect(
    instance: &Arc<NativeCoreInstance>,
) -> Result<easytier_core::gateway::DataPlaneTcpStream> {
    let target: SocketAddr = format!("{HOST}:{PORT}").parse()?;
    tokio::time::timeout(Duration::from_secs(18), async {
        loop {
            if let Ok(stream) = instance
                .data_plane_tcp_connect(target, Duration::from_secs(3))
                .await
            {
                return stream;
            }
            tokio::time::sleep(Duration::from_millis(350)).await;
        }
    })
    .await
    .context("EasyTier peer unreachable")
}

pub async fn dial(id: &str, key: &str, client: TcpStream) -> Result<()> {
    let instance = create_native_instance(config(id, decode(key)?, None, PEERS)?)?;
    instance.start().await?;
    let result = async {
        let stream = connect(&instance).await?;
        super::bridge(client, stream).await
    }
    .await;
    let _ = tokio::time::timeout(Duration::from_secs(2), instance.stop()).await;
    result
}

#[cfg(feature = "host")]
fn apply(instance: &NativeCoreInstance, grants: &[super::host::Grant]) -> Result<()> {
    use easytier_core::peers::credential_manager::CredentialUpsertOptions;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs() as i64;
    for old in instance.credential_snapshots() {
        if !grants
            .iter()
            .any(|g| g.id == old.credential_id && g.expires > now)
        {
            instance.revoke_credential(&old.credential_id)?;
        }
    }
    for grant in grants.iter().filter(|g| g.expires > now) {
        instance.upsert_credential(CredentialUpsertOptions {
            credential_id: grant.id.clone(),
            credential_secret: grant.key.clone(),
            groups: vec![],
            allow_relay: false,
            allowed_proxy_cidrs: vec![],
            expiry_unix: grant.expires,
            reusable: true,
        })?;
    }
    Ok(())
}

// Disabling one channel aborts its worker while the other channels stay
// alive. Cancel EasyTier's own runtime as well as our listener and streams.
#[cfg(feature = "host")]
struct StopOnDrop(Arc<NativeCoreInstance>);
#[cfg(feature = "host")]
impl Drop for StopOnDrop {
    fn drop(&mut self) {
        let instance = self.0.clone();
        tokio::spawn(async move {
            instance.stop().await;
        });
    }
}

#[cfg(feature = "host")]
pub async fn serve(
    seed: [u8; 32],
    port: u16,
    mut updates: tokio::sync::watch::Receiver<Vec<super::host::Grant>>,
) -> Result<()> {
    use sha2::{Digest, Sha256};
    let id = format!("{:x}", Sha256::digest(seed));
    let secret = STANDARD.encode(Sha256::digest(
        [b"dwo-et-secret".as_slice(), &seed].concat(),
    ));
    let instance = create_native_instance(config(&id, seed, Some(secret), PEERS)?)?;
    instance.start().await?;
    let _stop = StopOnDrop(instance.clone());
    use easytier_core::connectivity::manual::ManualConnectorStatus;
    apply(&instance, &updates.borrow_and_update())?;
    let mut listener = instance
        .data_plane_tcp_bind(PORT, Duration::from_secs(8))
        .await?;
    let mut tasks = tokio::task::JoinSet::new();
    let mut check = tokio::time::interval(Duration::from_secs(2));
    let mut reported = None;
    let started = tokio::time::Instant::now();
    loop {
        tokio::select! {
            _ = check.tick() => {
                let ready = instance.list_connectors().iter()
                    .any(|peer| peer.status == ManualConnectorStatus::Connected);
                if reported != Some(ready) && (ready || started.elapsed() >= Duration::from_secs(12)) {
                    if ready {
                        super::host::connected("easytier", format!("easytier://{id}/"));
                    } else {
                        super::host::report("easytier", "unavailable", None);
                    }
                    reported = Some(ready);
                }
            }
            update = updates.changed() => {
                if update.is_err() { return Ok(()); }
                apply(&instance, &updates.borrow_and_update())?;
            }
            Some(_) = tasks.join_next() => {}
            accepted = listener.accept() => {
                let (stream, _) = accepted?;
                if tasks.len() < 64 {
                    tasks.spawn(async move {
                        let local = TcpStream::connect((std::net::Ipv4Addr::LOCALHOST, port)).await?;
                        super::bridge(local, stream).await
                    });
                }
            }
        }
    }
}

#[cfg(all(test, feature = "host"))]
#[tokio::test]
async fn credential_tcp_roundtrip() -> Result<()> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let shared = TomlConfig::default();
    let mut flags = shared.get_flags();
    flags.no_tun = true;
    flags.enable_ipv6 = false;
    flags.disable_upnp = true;
    flags.disable_udp_hole_punching = true;
    flags.disable_tcp_hole_punching = true;
    shared.set_flags(flags);
    shared.set_network_identity(NetworkIdentity::new("shared".into(), "test".into()));
    shared.set_secure_mode(Some(normalize_secure_mode_config(SecureModeConfig {
        enabled: true,
        ..Default::default()
    })?));
    shared.set_listeners(vec!["tcp://127.0.0.1:0".parse()?]);
    let relay = create_native_instance(shared)?;
    relay.start().await?;
    let peer = relay
        .running_listeners()
        .into_iter()
        .find(|u| u.scheme() == "tcp")
        .context("no listener")?;
    let make = |seed, secret| -> Result<_> {
        let cfg = config(&"ac".repeat(32), [seed; 32], secret, &[peer.as_str()])?;
        let mut flags = cfg.get_flags();
        flags.disable_udp_hole_punching = true;
        cfg.set_listeners(vec![]);
        cfg.set_flags(flags);
        create_native_instance(cfg)
    };
    let host = make(11, Some("test-secret".into()))?;
    host.start().await?;
    let expires = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs() as i64
        + 120;
    apply(
        &host,
        &[super::host::Grant {
            id: "invite".into(),
            key: STANDARD.encode([22; 32]),
            expires,
        }],
    )?;
    let mut listener = host
        .data_plane_tcp_bind(PORT, Duration::from_secs(8))
        .await?;
    let client = make(22, None)?;
    client.start().await?;
    let exchange = async {
        let (mut peer, (mut local, _)) = tokio::try_join!(connect(&client), async {
            Ok::<_, anyhow::Error>(listener.accept().await?)
        })?;
        peer.write_all(b"hi").await?;
        let mut buf = [0; 2];
        local.read_exact(&mut buf).await?;
        assert_eq!(&buf, b"hi");
        local.write_all(b"ok").await?;
        peer.read_exact(&mut buf).await?;
        assert_eq!(&buf, b"ok");
        apply(&host, &[])?;
        assert!(host.credential_snapshots().is_empty());
        Ok::<_, anyhow::Error>(())
    };
    let result = tokio::time::timeout(Duration::from_secs(20), exchange).await;
    if !matches!(result, Ok(Ok(()))) {
        eprintln!(
            "host {:?}, client {:?}",
            host.list_connectors(),
            client.list_connectors()
        );
        eprintln!(
            "peers: {} {}",
            host.peer_snapshots().await.len(),
            client.peer_snapshots().await.len()
        );
    }
    client.stop().await;
    host.stop().await;
    relay.stop().await;
    result?
}

/// Only synthetic data and disposable keys. Does not touch a user profile.
#[cfg(all(test, feature = "host"))]
#[tokio::test]
#[ignore = "requires EasyTier community rendezvous nodes"]
async fn public_easy_smoke() -> Result<()> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let id = format!("{:032x}", rand::random::<u128>());
    let client_key = rand::random();
    let host = create_native_instance(config(
        &id,
        rand::random(),
        Some(STANDARD.encode(rand::random::<[u8; 32]>())),
        PEERS,
    )?)?;
    let client = create_native_instance(config(&id, client_key, None, PEERS)?)?;
    host.start().await?;
    let expires = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_secs() as i64
        + 60;
    apply(
        &host,
        &[super::host::Grant {
            id: "invite".into(),
            key: STANDARD.encode(client_key),
            expires,
        }],
    )?;
    let mut listener = host
        .data_plane_tcp_bind(PORT, Duration::from_secs(8))
        .await?;
    client.start().await?;
    let result = tokio::time::timeout(Duration::from_secs(22), async {
        let (mut peer, (mut local, _)) = tokio::try_join!(connect(&client), async {
            Ok::<_, anyhow::Error>(listener.accept().await?)
        })?;
        peer.write_all(b"dwo").await?;
        let mut buf = [0; 3];
        local.read_exact(&mut buf).await?;
        assert_eq!(&buf, b"dwo");
        Ok::<_, anyhow::Error>(())
    })
    .await;
    eprintln!(
        "connections {:?} {:?}",
        host.list_connectors(),
        client.list_connectors()
    );
    eprintln!(
        "peers {} {}",
        host.peer_snapshots().await.len(),
        client.peer_snapshots().await.len()
    );
    client.stop().await;
    host.stop().await;
    result?
}
