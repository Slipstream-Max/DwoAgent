use std::collections::HashMap;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};

use anyhow::{Context, Result};
use dwo_agent_service::project::ProjectService;
use dwo_agent_service::{
    MessageId, SessionId, SessionListQuery, SessionLlmSettings, SessionService, SessionWorkspace,
    SqliteSessionRepository, TurnId,
};
use dwo_protocol::ReasoningOption;
use dwo_tools::SessionMode;
use serde::Serialize;
use serde_json::{Value, json};
use tokio_util::sync::CancellationToken;

use crate::schedule::ScheduleRuntime;
use dwo_channel_api::{ChannelControl, ChannelFactory, ChannelGatewayApi};
mod attachment_api;
mod channel_api;
mod channel_host;
mod config_api;
pub mod connection_terminals;
pub mod events;
mod hook_api;
mod model_api;
mod pairing;
mod prefs_api;
mod profile_store;
mod project_api;
mod prompt_api;
mod runtime_api;
mod schedule_api;
pub(crate) mod session_api;
pub(crate) mod session_manager;
mod session_notify;
mod skill_api;
mod storage_api;
mod tunnel_api;
mod usage_api;
mod websocket_api;
mod workspace_api;
use events::{EventReadResult, HostEventHub};
use profile_store::ProfileStore;
pub use tunnel_api::TunnelState;
pub use websocket_api::WebsocketRuntime;

type WorkspaceRepairFuture =
    Pin<Box<dyn Future<Output = Result<Option<(SessionWorkspace, PathBuf)>>> + Send>>;

pub struct Host {
    service: Arc<SessionService>,
    sessions: Arc<session_manager::SessionManager>,
    pub channel_gateway: Arc<dyn ChannelGatewayApi>,
    pub schedule: Arc<ScheduleRuntime>,
    projects: Arc<ProjectService>,
    channels: Arc<dyn ChannelControl>,
    profile_root: PathBuf,
    profile_data_protection: dwo_platform::file_guard::Protection,
    profile: ProfileStore,
    shutdown: CancellationToken,
    events: Arc<HostEventHub>,
    request_cache: tokio::sync::Mutex<HashMap<String, CachedRequest>>,
    a2a_send_locks: tokio::sync::Mutex<HashMap<String, std::sync::Weak<tokio::sync::Mutex<()>>>>,
    uploads: tokio::sync::Mutex<HashMap<String, attachment_api::AttachmentUpload>>,
    websocket_running: AtomicBool,
    tunnel_states: RwLock<std::collections::BTreeMap<String, TunnelState>>,
    lan_certificate: tokio::sync::OnceCell<websocket_api::LanCertificate>,
    pairing: pairing::Pairing,
    prefs_lock: tokio::sync::Mutex<()>,
    shutdown_scheduled: AtomicBool,
}

#[derive(Default)]
pub struct HostSessionOptions {
    pub title: Option<String>,
    pub cwd: Option<PathBuf>,
    /// Attach a cwd-created session to an existing project at the same path.
    pub adopt_project: bool,
    pub project_id: Option<String>,
    pub section_id: Option<String>,
    pub from: Option<SessionId>,
    /// Fork only through this 1-based turn.
    pub fork_turn: Option<u32>,
    /// Fork only through this turn id (used by the desktop chat action).
    pub fork_turn_id: Option<TurnId>,
    /// Fork only through this user prompt (used by the desktop chat action).
    pub fork_message_id: Option<MessageId>,
    /// Fork through the newest turn when no turn is specified.
    pub fork_latest: bool,
    pub parent_session_id: Option<SessionId>,
    pub mode: Option<SessionMode>,
    pub persistent: Option<bool>,
    pub model: Option<String>,
    pub reasoning: Option<String>,
    pub origin_account_id: Option<String>,
}

struct CachedRequest {
    method: String,
    params: Value,
    result: Value,
    expires_at: std::time::Instant,
    bytes: usize,
}

const REQUEST_CACHE_MAX_ENTRIES: usize = 128;
const REQUEST_CACHE_MAX_BYTES: usize = 1024 * 1024;
const REQUEST_CACHE_MAX_ENTRY_BYTES: usize = 512 * 1024;

/// Insert an idempotent reply while keeping the cache inside its entry and byte
/// budgets. All entries share one TTL, so the soonest expiry is the oldest
/// insert and goes first.
fn store_cached_request(
    cache: &mut HashMap<String, CachedRequest>,
    key: String,
    entry: CachedRequest,
) {
    cache.remove(&key);
    while !cache.is_empty()
        && (cache.len() >= REQUEST_CACHE_MAX_ENTRIES
            || cache.values().map(|item| item.bytes).sum::<usize>() + entry.bytes
                > REQUEST_CACHE_MAX_BYTES)
    {
        let oldest = cache
            .iter()
            .min_by_key(|(_, item)| item.expires_at)
            .map(|(key, _)| key.clone());
        let Some(oldest) = oldest else {
            break;
        };
        cache.remove(&oldest);
    }
    cache.insert(key, entry);
}

#[cfg(test)]
mod cache_tests {
    use super::*;

    fn entry(bytes: usize, ttl_secs: u64) -> CachedRequest {
        CachedRequest {
            method: "session.prompt".into(),
            params: json!({}),
            result: json!({}),
            expires_at: std::time::Instant::now() + std::time::Duration::from_secs(ttl_secs),
            bytes,
        }
    }

    #[test]
    fn byte_budget_evicts_the_oldest_reply() {
        let mut cache = HashMap::new();
        for index in 0..4 {
            store_cached_request(
                &mut cache,
                format!("k{index}"),
                entry(REQUEST_CACHE_MAX_BYTES / 2, index),
            );
        }
        assert!(cache.len() < 4);
        assert!(cache.values().map(|item| item.bytes).sum::<usize>() <= REQUEST_CACHE_MAX_BYTES);
        assert!(!cache.contains_key("k0"), "oldest reply is evicted first");
        assert!(cache.contains_key("k3"));
    }

    #[test]
    fn replacing_a_key_releases_the_previous_payload() {
        let mut cache = HashMap::new();
        store_cached_request(
            &mut cache,
            "same".into(),
            entry(REQUEST_CACHE_MAX_BYTES / 2, 1),
        );
        store_cached_request(&mut cache, "same".into(), entry(1024, 1));
        assert_eq!(cache.len(), 1);
        assert_eq!(cache["same"].bytes, 1024);
    }
}

#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AvailableModel {
    pub(crate) id: String,
    pub(crate) name: String,
    pub(crate) provider: String,
    pub(crate) capabilities: AvailableModelCapabilities,
    pub(crate) reasoning: Vec<ReasoningOption>,
    pub(crate) default_reasoning: String,
}

#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AvailableModelCapabilities {
    pub(crate) image: bool,
    pub(crate) audio: bool,
    pub(crate) video: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) image_file_url: Option<String>,
    pub(crate) tool_calls: bool,
    pub(crate) hosted_tools: Vec<String>,
}

/// Resolve the identity that owns the terminal job containing `peer`.
///
/// Only processes started by a session's terminal tool are inside such a job,
/// so a hit means "an agent invoked this". A miss (for example the desktop or
/// the CLI run by a human) leaves the caller unset.
fn resolve_peer_identity(peer: Option<u32>) -> Option<dwo_pty::identity::ProcessIdentity> {
    #[cfg(any(windows, target_os = "linux", target_os = "macos"))]
    {
        peer.and_then(dwo_pty::identity::identity_for_pid)
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        let _ = peer;
        None
    }
}

/// Only methods with caller-aware semantics receive the terminal job identity.
/// Strict settings/model parameter types reject unknown fields.
fn with_caller_session(method: &str, params: Value, caller: &str) -> Value {
    if !matches!(
        method,
        "session.list"
            | "session.prompt"
            | "session.set"
            | "session.cancel"
            | "session.killTerminal"
            | "session.resume"
            | "channel.send"
    ) && !method.starts_with("schedule.")
    {
        return params;
    }
    let mut object = match params {
        Value::Object(object) => object,
        _ => serde_json::Map::new(),
    };
    object.insert("callerSessionId".to_string(), json!(caller));
    Value::Object(object)
}

impl Host {
    pub async fn build(
        config_path: impl AsRef<Path>,
        factory: Arc<dyn ChannelFactory>,
    ) -> Result<Arc<Self>> {
        let profile_root = profile_root(config_path.as_ref())?;
        prepare_secret_directory(&profile_root)?;
        let profile_data_protection = dwo_platform::file_guard::Protection::install(
            &profile_root,
            &["runtime", "channels", "secrets", "database"],
            &[
                // SQLite owns its database, WAL and shared-memory locks.
                dwo_platform::file_guard::Skip::Directory("sessions"),
                dwo_platform::file_guard::Skip::Directory("workspaces"),
                dwo_platform::file_guard::Skip::Directory("workspace"),
                dwo_platform::file_guard::Skip::File("dwo.sqlite3"),
                dwo_platform::file_guard::Skip::File("dwo.sqlite3-wal"),
                dwo_platform::file_guard::Skip::File("dwo.sqlite3-shm"),
                dwo_platform::file_guard::Skip::File("AGENTS.md"),
                dwo_platform::file_guard::Skip::File("overview.md"),
                dwo_platform::file_guard::Skip::Extension("log"),
                dwo_platform::file_guard::Skip::Extension("tmp"),
            ],
        );
        let protection = profile_data_protection.report();
        tracing::info!(
            event = "profile_data.protection_installed",
            capability = ?dwo_platform::file_guard::capability(),
            guarded = protection.guarded,
            failed = protection.failed,
            "profile data file protection installed"
        );
        dwo_platform::atomic_file::restrict_private(&profile_root.join("profile.yaml"))
            .context("restrict profile credentials")?;
        crate::migrations::run_if_needed(&profile_root).await?;
        if let Some(bundled_catalog) = dwo_agent_service::locate_bundled_catalog_path() {
            let dst = profile_root.join(dwo_agent_service::MODEL_CATALOG_FILE);
            if let Err(error) = dwo_agent_service::seed_bundled_catalog_preserving_profiles(
                &profile_root,
                &bundled_catalog,
                &dst,
            ) {
                tracing::warn!(
                    error = %error,
                    "failed to seed bundled config/models/model-catalog.yaml"
                );
            }
        }
        if let Some(bundled_providers) = dwo_agent_service::locate_bundled_provider_catalog_path() {
            let dst = profile_root.join(dwo_agent_service::PROVIDER_CATALOG_FILE);
            if dwo_agent_service::should_seed_provider_catalog(&bundled_providers, &dst) {
                if let Some(parent) = dst.parent() {
                    let _ = std::fs::create_dir_all(parent);
                }
                if let Err(error) = std::fs::copy(&bundled_providers, &dst) {
                    tracing::warn!(
                        error = %error,
                        "failed to seed bundled config/providers/provider-catalog.yaml"
                    );
                }
            }
        }
        probe_env_providers_for_onboarding(&profile_root).await;
        let (profile_store, loaded_profile) = ProfileStore::load(profile_root.clone())?;
        let (default_model, default_reasoning, default_mode, subagent_defaults, initial_channels) = {
            let runtime = profile_store.read();
            let (model, reasoning, mode) = runtime.defaults();
            (
                model,
                reasoning,
                mode,
                runtime.subagent.clone(),
                runtime.config.channels.clone(),
            )
        };
        let state_db = profile_root.join(dwo_agent_service::STATE_DB_FILE);
        let repository = Arc::new(SqliteSessionRepository::new_at(&state_db).await?);
        let projects = Arc::new(ProjectService::open_sqlite(&state_db)?);
        let resolver_root = profile_root.clone();
        let workspace_resolver = Arc::new(
            move |session_id: &SessionId, workspace: &SessionWorkspace| {
                resolve_workspace_path(&resolver_root, session_id, workspace)
            },
        );
        let bundle = factory.create(&profile_root, &initial_channels).await?;
        let service = Arc::new(SessionService::from_profile(
            repository,
            loaded_profile,
            workspace_resolver,
        )?);
        let repair_projects = projects.clone();
        let repair_service = service.clone();
        let repair_root = profile_root.clone();
        service.set_workspace_repairer(Arc::new(
            move |session_id: SessionId| -> WorkspaceRepairFuture {
                let projects = repair_projects.clone();
                let service = repair_service.clone();
                let root = repair_root.clone();
                Box::pin(async move {
                    let Some((project, assignment)) = projects.locate_session(session_id.as_str())
                    else {
                        return Ok(None);
                    };
                    let Ok(target) =
                        session_manager::project_directory(&project, Some(&assignment.section_id))
                    else {
                        return Ok(None);
                    };
                    if target.is_dir() {
                        return Ok(Some((
                            SessionWorkspace::External {
                                pwd: target.clone(),
                            },
                            target,
                        )));
                    }
                    if project.pwd.is_dir() {
                        return Ok(Some((
                            SessionWorkspace::External {
                                pwd: project.pwd.clone(),
                            },
                            project.pwd.clone(),
                        )));
                    }
                    // The project folder is gone: put the project on a fresh workspace and
                    // re-hang every remaining session of the project onto it.
                    let workspace = project_workspace_path(&root, &project.id);
                    tokio::fs::create_dir_all(&workspace).await?;
                    let updated =
                        projects.update_project(&project.id, None, Some(workspace.clone()))?;
                    rehang_project_sessions(&projects, &service, &updated.id, Some(&session_id))
                        .await?;
                    Ok(Some((
                        SessionWorkspace::External {
                            pwd: workspace.clone(),
                        },
                        workspace,
                    )))
                })
            },
        ));
        let shutdown = CancellationToken::new();
        let contacts_service = service.clone();
        let contacts_shutdown = shutdown.clone();
        tokio::spawn(async move {
            tokio::select! {
                _ = contacts_shutdown.cancelled() => {},
                _ = contacts_service.run_contact_pump() => {},
            }
        });
        let idle_service = service.clone();
        let idle_shutdown = shutdown.clone();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = tokio::time::sleep(std::time::Duration::from_secs(30)) => {
                        idle_service.unload_idle(std::time::Duration::from_secs(5 * 60)).await;
                    }
                    _ = idle_shutdown.cancelled() => break,
                }
            }
        });
        let cleanup_projects = projects.clone();
        let cleanup_root = profile_root.clone();
        service.set_deletion_hook(Arc::new(move |session_id, workspace| {
            if let Err(error) = cleanup_projects.unassign_session(session_id.as_str()) {
                tracing::error!(
                    event = "session.project_cleanup_failed",
                    session_id = %session_id,
                    error = %error,
                    "remove deleted session from projects failed"
                );
            }
            if matches!(workspace, SessionWorkspace::Managed) {
                let path = managed_workspace_path(&cleanup_root, session_id);
                if path.is_dir()
                    && let Err(error) = std::fs::remove_dir_all(&path)
                {
                    tracing::error!(
                        event = "session.workspace_cleanup_failed",
                        session_id = %session_id,
                        error = %error,
                        "remove deleted session workspace failed"
                    );
                }
            }
        }));
        let sessions = Arc::new(session_manager::SessionManager::new(
            service.clone(),
            projects.clone(),
            profile_root.clone(),
            SessionLlmSettings::new(default_model, default_reasoning),
            default_mode,
            subagent_defaults,
        ));
        let events = Arc::new(HostEventHub::new());
        let schedule = ScheduleRuntime::new_with_db(
            service.clone(),
            projects.clone(),
            sessions.clone(),
            state_db.clone(),
            shutdown.clone(),
            events.clone(),
        )?;
        let host = Arc::new(Self {
            service,
            sessions,
            channel_gateway: bundle.gateway,
            schedule,
            projects,
            channels: bundle.control,
            profile_root: profile_root.clone(),
            profile_data_protection,
            profile: profile_store,
            shutdown,
            events,
            request_cache: tokio::sync::Mutex::new(HashMap::new()),
            a2a_send_locks: tokio::sync::Mutex::new(HashMap::new()),
            uploads: tokio::sync::Mutex::new(HashMap::new()),
            websocket_running: AtomicBool::new(false),
            tunnel_states: RwLock::new(std::collections::BTreeMap::new()),
            lan_certificate: tokio::sync::OnceCell::new(),
            pairing: pairing::Pairing::new(profile_root.join("secrets/devices.secret")),
            prefs_lock: tokio::sync::Mutex::new(()),
            shutdown_scheduled: AtomicBool::new(false),
        });
        attachment_api::cleanup_incoming_attachments(&profile_root).await;
        attachment_api::cleanup_stale_draft_attachments(&profile_root).await;
        let mut session_changes = host.service.subscribe_changes();
        let session_events = host.events.clone();
        let session_service = Arc::downgrade(&host.service);
        let session_shutdown = host.shutdown.clone();
        tokio::spawn(async move {
            loop {
                let change = tokio::select! {
                    _ = session_shutdown.cancelled() => break,
                    event = session_changes.recv() => event,
                };
                match change {
                    Ok(id) => {
                        let Some(service) = session_service.upgrade() else {
                            break;
                        };
                        session_events.publish_session_change(&service, id).await;
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                        // An ID-less invalidation tells clients to reconcile the inventory.
                        session_events.publish("session.changed", json!({})).await;
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                }
            }
        });
        host.gateway().start_all(host.clone()).await;
        host.start_session_notifier();
        host.start_profile_watcher()?;
        host.schedule.start();
        host.adopt_all_project_sessions().await;
        dwo_agent_service::reclaim_os_heaps();
        Ok(host)
    }

    pub fn shutdown_token(&self) -> CancellationToken {
        self.shutdown.clone()
    }

    /// Attach unassigned sessions whose cwd is exactly this project's root.
    /// Sessions created with an explicit `--cwd` are intentionally project-less
    /// until a project exists for that directory; this reconciles both existing
    /// data and newly created/updated projects.
    pub(crate) async fn adopt_sessions_for_project(&self, project_id: &str) -> Result<()> {
        let project = self.projects.get(project_id)?;
        if !project.pwd.is_dir() {
            return Ok(());
        }

        let mut cursor = None;
        loop {
            let query = SessionListQuery {
                cwd: Some(project.pwd.clone()),
                ..SessionListQuery::new(cursor, Some(500))
            };
            let page = self.service.list(query).await?;
            for item in &page.sessions {
                if self
                    .projects
                    .locate_session(item.session_id.as_str())
                    .is_some()
                {
                    continue;
                }
                if let Err(error) = self
                    .sessions
                    .assign(
                        &project.id,
                        Some(&project.default_section_id),
                        &item.session_id,
                    )
                    .await
                {
                    tracing::warn!(
                        event = "project.session_adoption_failed",
                        project_id = %project.id,
                        session_id = %item.session_id,
                        error = %format!("{error:#}"),
                        "adopt cwd session into project failed"
                    );
                }
            }
            let Some(next) = page.next_cursor else {
                break;
            };
            if cursor == Some(next) {
                break;
            }
            cursor = Some(next);
        }
        Ok(())
    }

    async fn adopt_all_project_sessions(&self) {
        for project in self.projects.list() {
            if let Err(error) = self.adopt_sessions_for_project(&project.id).await {
                tracing::warn!(
                    event = "project.session_adoption_failed",
                    project_id = %project.id,
                    error = %format!("{error:#}"),
                    "adopt cwd sessions for project failed"
                );
            }
        }
    }

    pub async fn shutdown(&self) {
        self.shutdown.cancel();
        let gateway = self.gateway();
        tokio::join!(gateway.stop_all(), self.service.shutdown());
        self.profile_data_protection.release();
    }

    async fn handle_method(self: &Arc<Self>, method: &str, params: Value) -> Result<Value> {
        if method.starts_with("project.") {
            return self.dispatch_project(method, params).await;
        }
        if method.starts_with("attachment.") {
            return self.dispatch_attachment(method, params).await;
        }
        if method.starts_with("workspace.") {
            return self.dispatch_workspace(method, params).await;
        }
        if method.starts_with("websocket.") {
            return self.dispatch_websocket(method, params).await;
        }
        if method.starts_with("tunnel.") {
            return self.dispatch_tunnel(method, params).await;
        }
        if method.starts_with("device.") {
            return self.dispatch_pairing(method, params).await;
        }
        if method.starts_with("channel.") {
            return self.dispatch_channel(method, params).await;
        }
        if method.starts_with("schedule.") {
            return self.dispatch_schedule(method, params).await;
        }
        if method.starts_with("skill.") {
            return self.dispatch_skill(method, params).await;
        }
        if method.starts_with("hook.") {
            return self.dispatch_hook(method, params).await;
        }
        if method.starts_with("storage.") {
            return self.dispatch_storage(method, params).await;
        }
        if method.starts_with("usage.") {
            return self.dispatch_usage(method, params).await;
        }
        if method.starts_with("model.") || method.starts_with("provider.") {
            return self.dispatch_model(method, params).await;
        }
        if method.starts_with("prompt.") {
            return self.dispatch_prompt_resource(method, params).await;
        }
        if method.starts_with("session.") {
            return self.dispatch_session(method, params, None).await;
        }
        match method {
            "dwo.capabilities" => Ok(serde_json::to_value(dwo_protocol::capabilities())?),
            "host.bootstrap" => self.host_bootstrap().await,
            "event.read" => Ok(serde_json::to_value(self.event_page(&params, false).await)?),
            "daemon.get" if params.get("healthOnly").and_then(Value::as_bool) == Some(true) => {
                // A connection probe needs neither a database inventory nor
                // the platform's autostart and power settings.
                Ok(json!({
                    "healthy": !self.shutdown.is_cancelled()
                        && !self.shutdown_scheduled.load(Ordering::Acquire),
                    "profileRoot": self.profile_root,
                }))
            }
            "daemon.get" => self.daemon_get().await,
            "daemon.set" => {
                let params: runtime_api::DaemonSetParam = serde_json::from_value(params)?;
                self.daemon_set(params).await
            }
            "daemon.stop" => {
                // Let the transport write the RPC acknowledgement before its
                // shutdown select branch closes the connection. Without this,
                // the desktop waits for its management timeout before closing.
                if !self.shutdown_scheduled.swap(true, Ordering::AcqRel) {
                    let shutdown = self.shutdown.clone();
                    tokio::spawn(async move {
                        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                        shutdown.cancel();
                    });
                }
                Ok(json!({"stopping": true}))
            }
            "config.get" => Ok(self.config_get()),
            "config.set" => {
                let params: config_api::ConfigSetParam = serde_json::from_value(params)?;
                self.config_set(params).await
            }
            "client.prefs.get" => self.client_prefs_get().await,
            "client.prefs.set" => self.client_prefs_set(params).await,
            "onboarding.get" => self.onboarding_get().await,
            "onboarding.set" => self.onboarding_set(params).await,
            other => anyhow::bail!("unknown RPC method: {other}"),
        }
    }

    async fn host_bootstrap(self: &Arc<Self>) -> Result<Value> {
        let cursor = self.events.current_cursor().await;
        let daemon = self.daemon_get().await?;
        let config = self.config_get();
        let providers = self.provider_list_all(None)?;
        let models = self.model_list_available()?;
        let projects = serde_json::to_value(self.projects.list())?;
        let sessions = serde_json::to_value(
            self.service
                .list(SessionListQuery {
                    include_archived: true,
                    ..SessionListQuery::new(None, Some(500))
                })
                .await?,
        )?;
        let channels = self.channel_list().await?;
        let skills = self.skill_list_for(None, None).await?;
        let prefs = self.client_prefs_get().await?;
        let onboarding = self.onboarding_get().await?;
        Ok(json!({
            "bootId": self.events.boot_id(),
            "cursor": cursor,
            "daemon": daemon,
            "config": config,
            "providers": providers,
            "models": models,
            "projects": projects,
            "sessions": sessions,
            "channels": channels,
            "skills": skills,
            "prefs": prefs,
            "onboarding": onboarding,
        }))
    }

    /// Dispatch a transport request with client-scoped retry de-duplication.
    ///
    /// Only side-effecting methods are cached. A request id reused with a different method or
    /// payload is rejected instead of returning an unrelated result.
    pub async fn handle_request(
        self: &Arc<Self>,
        client_id: &str,
        request_id: &str,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        self.handle_request_from(None, client_id, request_id, method, params)
            .await
    }

    /// Dispatch a transport request carrying the peer process id, when the
    /// transport can report one.
    ///
    /// The peer pid is resolved against the terminal job objects the daemon
    /// owns. A request issued from inside an agent terminal therefore carries
    /// that agent's session id as `caller_session_id`, *overriding* whatever
    /// the client put there: the claim is not trusted, the ancestry is.
    pub async fn handle_request_from(
        self: &Arc<Self>,
        peer: Option<u32>,
        client_id: &str,
        request_id: &str,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        self.handle_request_from_with_stream(peer, client_id, request_id, method, params, None)
            .await
    }

    /// The optional channel belongs to this RPC connection, never to a session watch.
    pub async fn handle_request_from_with_stream(
        self: &Arc<Self>,
        peer: Option<u32>,
        client_id: &str,
        request_id: &str,
        method: &str,
        params: Value,
        btw_events: Option<tokio::sync::mpsc::Sender<dwo_agent_service::ModelStreamEvent>>,
    ) -> Result<Value> {
        let mut params = params;
        let agent_claim = params
            .as_object_mut()
            .and_then(|object| object.remove("agentOriginClaim"));
        let peer_identity = resolve_peer_identity(peer);
        let peer_is_agent = peer_identity.is_some();
        let params = match peer_identity {
            Some(identity) => {
                anyhow::ensure!(
                    agent_claim
                        .as_ref()
                        .is_none_or(|claim| claim.as_str() == Some(identity.session_id.as_str())),
                    "agent origin does not match the trusted process identity"
                );
                if !dwo_protocol::is_agent_allowed(method) {
                    return Err(dwo_protocol::TypedRpcError::permission_denied(format!(
                        "method {method} is not permitted from an agent terminal"
                    ))
                    .into());
                }
                with_caller_session(method, params, &identity.session_id)
            }
            None => {
                anyhow::ensure!(
                    agent_claim.is_none(),
                    "agent process identity cannot be verified on this platform or transport"
                );
                let mut params = params;
                if let Value::Object(object) = &mut params {
                    anyhow::ensure!(
                        object.get("caller_session_id").is_none_or(Value::is_null)
                            && object.get("callerSessionId").is_none_or(Value::is_null),
                        "unverified agent identity: cannot treat a claimed agent as an unrestricted human caller"
                    );
                    object.remove("caller_session_id");
                    object.remove("callerSessionId");
                }
                params
            }
        };
        let mut params = params;
        if method == "session.prompt"
            && let Value::Object(object) = &mut params
        {
            let principal = object
                .get("callerSessionId")
                .and_then(Value::as_str)
                .unwrap_or("human");
            let id = format!("{principal}:{request_id}");
            object.insert("_a2a_send_id".into(), json!(id));
        }
        // A temporary exchange must not leave its prompt or answer in the replay cache.
        if method == "session.btw" {
            return self.dispatch_session(method, params, btw_events).await;
        }
        let cacheable = dwo_protocol::is_side_effect_method(method);
        let cache_key = format!("{client_id}:{request_id}");
        if cacheable {
            let now = std::time::Instant::now();
            let mut cache = self.request_cache.lock().await;
            cache.retain(|_, entry| entry.expires_at > now);
            if let Some(entry) = cache.get(&cache_key) {
                if entry.method != method || entry.params != params {
                    anyhow::bail!(
                        "request id {request_id} was reused with different method or params"
                    );
                }
                return Ok(entry.result.clone());
            }
        }
        if method == "dwo.capabilities" && peer_is_agent {
            return Ok(serde_json::to_value(dwo_protocol::capabilities_for(
                false, true,
            ))?);
        }
        let request_params = params.clone();
        let result = self.handle_method(method, params).await?;
        if cacheable {
            let bytes = [&request_params, &result]
                .into_iter()
                .map(|value| serde_json::to_vec(value).map_or(0, |encoded| encoded.len()))
                .sum();
            // Prompts can carry multi-megabyte image payloads. Replaying a large
            // result is cheaper to redo than to keep resident for five minutes.
            if bytes <= REQUEST_CACHE_MAX_ENTRY_BYTES {
                let mut cache = self.request_cache.lock().await;
                store_cached_request(
                    &mut cache,
                    cache_key,
                    CachedRequest {
                        method: method.to_string(),
                        params: request_params,
                        result: result.clone(),
                        expires_at: std::time::Instant::now() + std::time::Duration::from_secs(60),
                        bytes,
                    },
                );
            }
        }
        Ok(result)
    }

    fn start_profile_watcher(self: &Arc<Self>) -> Result<()> {
        use notify::Watcher;
        let (changed, mut changes) = tokio::sync::mpsc::channel(1);
        let root = self.profile_root.clone();
        // Clean up empty legacy `resource/` folder if left over from older versions.
        let _ = std::fs::remove_dir(root.join("resource"));
        let agents_dir = root.join(dwo_agent_service::AGENTS_DIR);
        let providers_dir = root.join(dwo_agent_service::PROVIDERS_DIR);
        let models_dir = root.join(dwo_agent_service::MODELS_DIR);
        let secrets = root.join("secrets");
        let provider_secrets = secrets.join("providers");
        let invalidate = self.profile.invalidator();
        std::fs::create_dir_all(&agents_dir)?;
        std::fs::create_dir_all(&providers_dir)?;
        std::fs::create_dir_all(&models_dir)?;
        std::fs::create_dir_all(&provider_secrets)?;
        let agents_watch = agents_dir.clone();
        let providers_watch = providers_dir.clone();
        let models_watch = models_dir.clone();
        let mut watcher =
            notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
                let relevant = match event {
                    Ok(event) => {
                        if !matches!(event.kind, notify::EventKind::Access(_)) {
                            invalidate(&event.paths);
                        }
                        !matches!(event.kind, notify::EventKind::Access(_))
                            && event.paths.iter().any(|path| {
                                path == &root.join("profile.yaml")
                                    || path.starts_with(&agents_watch)
                                    || path.starts_with(&providers_watch)
                                    || path.starts_with(&models_watch)
                                    || path.starts_with(&provider_secrets)
                            })
                    }
                    Err(error) => {
                        tracing::warn!(%error, "profile filesystem watcher failed");
                        true
                    }
                };
                if relevant {
                    let _ = changed.try_send(());
                }
            })?;
        watcher.watch(&self.profile_root, notify::RecursiveMode::NonRecursive)?;
        watcher.watch(&agents_dir, notify::RecursiveMode::Recursive)?;
        watcher.watch(&providers_dir, notify::RecursiveMode::Recursive)?;
        watcher.watch(&models_dir, notify::RecursiveMode::Recursive)?;
        watcher.watch(&secrets, notify::RecursiveMode::Recursive)?;
        let host = self.clone();
        let shutdown = self.shutdown.clone();
        tokio::spawn(async move {
            let _watcher = watcher;
            loop {
                tokio::select! {
                    _ = shutdown.cancelled() => break,
                    event = changes.recv() => { if event.is_none() { break; } }
                }
                tokio::select! {
                    _ = shutdown.cancelled() => break,
                    _ = tokio::time::sleep(std::time::Duration::from_millis(200)) => {}
                }
                while changes.try_recv().is_ok() {}
                if let Err(error) = host.reload_profile_if_changed().await {
                    let _ = host
                        .events
                        .publish(
                            "config.apply_failed",
                            json!({"source": "profile", "error": format!("{error:#}")}),
                        )
                        .await;
                    tracing::warn!(event = "config.apply_failed", error = %format!("{error:#}"), "reload profile configuration failed; keeping previous configuration");
                }
            }
        });
        Ok(())
    }

    async fn event_page(&self, params: &Value, subscribing: bool) -> EventReadResult {
        let state = params.get("sessionState").and_then(Value::as_bool) == Some(true);
        let mut cursor = params.get("cursor").and_then(Value::as_u64);
        if subscribing && state && cursor.is_none() {
            // New state clients bootstrap from the compact snapshot. Only
            // replay changes after this watermark, not a previous backlog.
            cursor = Some(self.events.current_cursor().await);
        }
        let limit = params
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(if state { 256 } else { 50 }) as usize;
        let filter = params.get("event").and_then(Value::as_str);
        let expected_boot = params
            .get("bootId")
            .and_then(Value::as_str)
            .filter(|_| state);
        let mut page = self
            .events
            .read_for_boot(cursor, limit, filter, expected_boot)
            .await;
        if state {
            for event in &mut page.events {
                event.include_session_state();
            }
        }
        page
    }

    pub fn authorize_subscription(peer: Option<u32>, params: &Value) -> Result<()> {
        // Subscriptions bypass handle_request_from; enforce its trusted IPC
        // identity checks before exposing any replay or live session state.
        if resolve_peer_identity(peer).is_some()
            || params.get("agentOriginClaim").is_some()
            || params
                .get("callerSessionId")
                .is_some_and(|id| !id.is_null())
            || params
                .get("caller_session_id")
                .is_some_and(|id| !id.is_null())
        {
            return Err(dwo_protocol::TypedRpcError::permission_denied(
                "subscription requires a human caller",
            )
            .into());
        }
        Ok(())
    }

    pub async fn subscribe_events_from(
        &self,
        peer: Option<u32>,
        params: &Value,
    ) -> Result<(
        EventReadResult,
        tokio::sync::broadcast::Receiver<events::HostEvent>,
    )> {
        Self::authorize_subscription(peer, params)?;
        let receiver = self.events.subscribe();
        let replay = self.event_page(params, true).await;
        Ok((replay, receiver))
    }

    pub async fn subscribe_events(
        &self,
        cursor: Option<u64>,
        limit: usize,
        event: Option<&str>,
    ) -> (
        EventReadResult,
        tokio::sync::broadcast::Receiver<events::HostEvent>,
    ) {
        let receiver = self.events.subscribe();
        let replay = self.events.read(cursor, limit, event).await;
        (replay, receiver)
    }
}

fn resolve_workspace_path(
    profile_root: &Path,
    session_id: &SessionId,
    workspace: &SessionWorkspace,
) -> Result<PathBuf> {
    match workspace {
        SessionWorkspace::Managed => Ok(managed_workspace_path(profile_root, session_id)),
        SessionWorkspace::External { pwd } => Ok(pwd.clone()),
    }
}

pub(crate) fn managed_workspace_path(profile_root: &Path, session_id: &SessionId) -> PathBuf {
    profile_root
        .join("runtime/workspaces")
        .join(session_id.as_str())
}

/// Workspace fallback for a project whose folder disappeared.
pub(crate) fn project_workspace_path(profile_root: &Path, project_id: &str) -> PathBuf {
    profile_root.join("runtime/workspaces").join(project_id)
}

/// Re-hang every session of a project onto its resolved project directory.
pub(crate) async fn rehang_project_sessions(
    projects: &ProjectService,
    service: &SessionService,
    project_id: &str,
    skip: Option<&SessionId>,
) -> Result<()> {
    let project = projects.get(project_id)?;
    for assignment in &project.session_assignments {
        let Ok(session_id) = SessionId::parse(assignment.session_id.clone()) else {
            continue;
        };
        if skip.is_some_and(|skip| skip == &session_id) {
            continue;
        }
        let Ok(dir) = session_manager::project_directory(&project, Some(&assignment.section_id))
        else {
            continue;
        };
        if !dir.is_dir() {
            continue;
        }
        if let Err(error) = service
            .rebind_workspace(
                &session_id,
                SessionWorkspace::External { pwd: dir.clone() },
                dir,
            )
            .await
        {
            tracing::warn!(
                session_id = %session_id,
                error = %error,
                "project session rebind failed"
            );
        }
    }
    Ok(())
}

fn validate_resource_name(name: &str) -> Result<()> {
    anyhow::ensure!(
        !name.is_empty() && name != "." && name != "..",
        "resource name must not be empty"
    );
    anyhow::ensure!(
        name == Path::new(name)
            .file_name()
            .and_then(|v| v.to_str())
            .unwrap_or_default(),
        "resource name must be a single path component"
    );
    anyhow::ensure!(
        !name.contains(['/', '\\']),
        "resource name must not contain path separators"
    );
    Ok(())
}

fn validate_markdown_name(name: &str) -> Result<()> {
    validate_resource_name(name)?;
    anyhow::ensure!(name.ends_with(".md"), "resource name must end with .md");
    Ok(())
}

/// Make sure `secrets/` exists and is owner-only before anything reads it.
///
/// Profiles written before machine-key secrets keep their `.dpapi` files
/// untouched; converting them is a one-off job for
/// `scripts/migrate-secrets.ps1`, not a startup path.
fn prepare_secret_directory(profile_root: &Path) -> Result<()> {
    let secrets_root = profile_root.join("secrets");
    std::fs::create_dir_all(&secrets_root)?;
    restrict_secret_directories(&secrets_root);
    Ok(())
}

/// Make every secret directory owner-only (0700 on Unix).
fn restrict_secret_directories(root: &Path) {
    let Ok(entries) = std::fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        if entry
            .file_type()
            .map(|file_type| file_type.is_dir())
            .unwrap_or(false)
        {
            restrict_secret_directories(&entry.path());
        }
    }
    if let Err(error) = dwo_platform::atomic_file::restrict_private_dir(root) {
        tracing::warn!(
            event = "secret.dir_permissions_failed",
            path = %root.display(),
            %error,
            "could not restrict secret directory permissions"
        );
    }
}

/// One-shot onboarding probe: on a brand-new profile (`onboarding.done == false`,
/// `envProbed == false`) with no `config/providers/provider-extra.yaml` yet, scan
/// `provider-catalog.yaml` `apiKeyEnv` entries once. Any provider whose environment
/// variable is currently set is written to `provider-extra.yaml` with `enabled: true`;
/// unset entries are left untouched, and `envProbed` is marked `true` so subsequent
/// restarts never re-enable a provider the user disabled or deleted.
async fn probe_env_providers_for_onboarding(profile_root: &Path) {
    let prefs_path = profile_root.join(dwo_agent_service::CLIENT_PREFS_FILE);
    let Ok(bytes) = tokio::fs::read(&prefs_path).await else {
        return;
    };
    let Ok(mut prefs) = serde_json::from_slice::<prefs_api::ClientPrefs>(&bytes) else {
        return;
    };
    let Some(mut onboarding) = prefs.onboarding else {
        return;
    };
    if onboarding.done || onboarding.env_probed {
        return;
    }
    let extra_path = profile_root.join(dwo_agent_service::PROVIDER_EXTRA_FILE);
    if extra_path.exists() {
        return;
    }
    if dwo_agent_service::resolve_catalog_path(Some(profile_root)).is_some()
        && let Ok(catalog) = dwo_agent_service::read_provider_catalog_at(Some(profile_root))
    {
        let detected = dwo_agent_service::probe_env_providers_from_catalog(&catalog);
        if !detected.is_empty() {
            match dwo_agent_service::serialize_extra_providers(&detected) {
                Ok(yaml) => {
                    if let Err(error) =
                        dwo_platform::atomic_file::write_private(&extra_path, yaml).await
                    {
                        tracing::warn!(
                            error = %error,
                            "failed to persist env-probed providers during onboarding"
                        );
                    } else {
                        tracing::info!(
                            count = detected.len(),
                            "enabled providers detected from environment variables during onboarding"
                        );
                    }
                }
                Err(error) => {
                    tracing::warn!(
                        error = %error,
                        "failed to serialize env-probed providers during onboarding"
                    );
                }
            }
        }
    }
    onboarding.env_probed = true;
    prefs.onboarding = Some(onboarding);
    if let Ok(updated) = serde_json::to_vec_pretty(&prefs) {
        let _ = dwo_platform::atomic_file::write_private(&prefs_path, updated).await;
    }
}

fn redacted_model_config(config: &dwo_agent_service::AgentModelConfig) -> Result<Value> {
    let mut value = serde_json::to_value(config)?;
    if let Some(root) = value.as_object_mut() {
        root.entry("providers".to_string())
            .or_insert_with(|| Value::Object(serde_json::Map::new()));
    }
    if let Some(providers) = value.get_mut("providers").and_then(Value::as_object_mut) {
        for (id, provider) in providers.iter_mut() {
            if let Some(object) = provider.as_object_mut() {
                let inline = object
                    .remove("apiKey")
                    .and_then(|value| value.as_str().map(str::to_owned))
                    .is_some_and(|value| !value.is_empty());
                let reference = object
                    .get("apiKeyRef")
                    .and_then(Value::as_str)
                    .is_some_and(|value| !value.is_empty());
                let enabled = config.providers.get(id).map(|p| p.enabled).unwrap_or(false);
                object.insert(
                    "apiKeyConfigured".to_string(),
                    Value::Bool(inline || reference),
                );
                object.insert("enabled".to_string(), Value::Bool(enabled));
                // Compatibility alias: active == enabled.
                object.insert("active".to_string(), Value::Bool(enabled));
            }
        }
    }
    Ok(value)
}

pub fn profile_root(config_path: &Path) -> Result<PathBuf> {
    let path = if config_path.is_dir() {
        config_path.to_path_buf()
    } else {
        config_path
            .parent()
            .context("config path has no parent")?
            .to_path_buf()
    };
    std::fs::canonicalize(&path).with_context(|| format!("resolve profile root {}", path.display()))
}

#[cfg(test)]
pub(crate) mod tests;
