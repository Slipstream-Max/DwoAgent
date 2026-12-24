//! Opt in from backend/ with `cargo test -p dwo-server --test mobile_client -- --ignored`.
//! Requires Flutter on PATH, desktop dependencies and a private IPv4 interface.
use std::fs;
use std::path::Path;
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, Result, ensure};
use dwo_host::Host;
use serde_json::json;
use tokio::process::Command;
use tokio::time::{sleep, timeout};

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "starts a temporary WSS host, Flutter and an interactive PTY"]
async fn paired_mobile_client_reconnects_and_uses_authorized_terminal() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let profile = temp.path().join("profile");
    let workspace = temp.path().join("workspace");
    fs::create_dir(&workspace)?;
    // Do not start a daemon, connect over IPC or use the installed profile.
    let port = std::net::TcpListener::bind(("0.0.0.0", 0))?
        .local_addr()?
        .port();
    fs::create_dir_all(profile.join(".agents"))?;
    fs::create_dir_all(profile.join("config/models"))?;
    fs::create_dir_all(profile.join("config/providers"))?;
    fs::write(profile.join(".agents/SYSTEM.md"), "Test agent")?;
    fs::write(
        profile.join("config/models/model-extra.yaml"),
        "families:
  deepseek:
    displayName: DeepSeek
    models:
      deepseek-v4-pro:
        modelName: DeepSeek V4 Pro
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
",
    )?;
    fs::write(
        profile.join("config/providers/provider-extra.yaml"),
        "providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://example.invalid
    enabled: true
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
",
    )?;
    let config = profile.join("profile.yaml");
    fs::write(
        &config,
        format!(
            "policyMode: confirm
websocket:
  enabled: true
  port: {port}
  mode: lan
  public:
    enabled: false
model:
  default:
    model: deepseek/deepseek-v4-pro
"
        ),
    )?;
    let host = Host::build(&config, dwo_channel_api::noop_factory()).await?;
    let listener = tokio::spawn(dwo_server::websocket::serve(host.clone()));
    let result = timeout(Duration::from_secs(150), exercise(&host, &workspace)).await;
    host.shutdown().await;
    timeout(Duration::from_secs(10), listener).await???;
    result.context("mobile integration timed out")?
}

async fn exercise(host: &Arc<Host>, workspace: &Path) -> Result<()> {
    timeout(Duration::from_secs(10), async {
        while host.websocket_status_value()["running"] != true {
            sleep(Duration::from_millis(40)).await;
        }
    })
    .await
    .context("temporary WSS host did not start")?;
    let request = |id, method, params| host.handle_request("local-test", id, method, params);
    request(
        "create",
        "session.add",
        json!({"cwd": workspace, "title": "Mobile live test"}),
    )
    .await?;
    let invite = request("invite", "device.invite.add", json!({})).await?;
    let routes = invite["routes"]
        .as_array()
        .context("missing invite routes")?;
    ensure!(
        !routes.is_empty() && routes.iter().all(|r| r["kind"] == "lan"),
        "test requires a private LAN interface and no public routes"
    );

    let desktop = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../desktop")
        .canonicalize()?;
    let mut child = Command::new(if cfg!(windows) {
        "flutter.bat"
    } else {
        "flutter"
    })
    .args(["test", "--no-pub", "test/mobile_live_host_test.dart"])
    .current_dir(desktop)
    .env(
        "DWO_LIVE_MOBILE_INVITE",
        invite["inviteLink"].as_str().context("missing invite")?,
    )
    .env("DWO_LIVE_MOBILE_WORKSPACE", workspace)
    .stdin(Stdio::null())
    // Neither an invite nor a credential may appear in diagnostic output.
    .stdout(Stdio::null())
    .stderr(Stdio::null())
    .kill_on_drop(true)
    .spawn()
    .context("could not start Flutter")?;

    let mut paired = None;
    let mut authorized = false;
    let mut revoked = false;
    for attempt in 0.. {
        if let Some(status) = child.try_wait()? {
            // Only report fixed test milestones, never client output or profile data.
            let phase = [
                "done",
                "disconnected",
                "revoked",
                "revoke-requested",
                "closed",
                "answer",
                "sent",
                "isolated",
                "opened",
                "reconnected",
                "authorized",
                "denied",
                "self-grant-refused",
                "connected",
                "paired",
                "pairing",
                "started",
            ]
            .into_iter()
            .find(|name| workspace.join(name).exists())
            .unwrap_or("Flutter startup");
            ensure!(
                status.success() && phase == "done" && authorized && revoked,
                "mobile client failed after stage '{phase}' ({status})"
            );
            break;
        }
        if let Some(id) = &paired {
            if !authorized && workspace.join("denied").exists() {
                let grant = request(
                    "grant",
                    "device.terminal.set",
                    json!({"id":id, "allow":true}),
                )
                .await?;
                ensure!(grant["allowTerminal"] == true, "terminal grant failed");
                authorized = true;
                fs::write(workspace.join("authorized"), [])?;
            } else if authorized && !revoked && workspace.join("revoke-requested").exists() {
                let revoke = request(
                    "revoke",
                    "device.terminal.set",
                    json!({"id":id, "allow":false}),
                )
                .await?;
                ensure!(
                    revoke["allowTerminal"] == false,
                    "terminal revocation failed"
                );
                revoked = true;
                fs::write(workspace.join("revoked"), [])?;
            }
        } else {
            let pending = host
                .handle_request(
                    "local-test",
                    &format!("poll-{attempt}"),
                    "device.pending.get",
                    json!({}),
                )
                .await?;
            if let Some(id) = pending["request"]["id"].as_str() {
                // Give the test the actual public device ID so the negative
                // permission check cannot pass just because the ID was invalid.
                fs::write(workspace.join("device-id"), id)?;
                request(
                    "approve",
                    "device.pending.set",
                    json!({"id":id,"allow":true}),
                )
                .await?;
                ensure!(
                    !host.device_terminal_allowed(id).await?,
                    "terminal enabled before consent"
                );
                paired = Some(id.to_owned());
            }
        }
        sleep(Duration::from_millis(80)).await;
    }
    Ok(())
}
