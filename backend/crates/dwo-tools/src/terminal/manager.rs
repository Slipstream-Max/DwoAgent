use std::collections::HashMap;
use std::fmt;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow};
use serde::{Serialize, Serializer};
use tokio::sync::{Mutex, RwLock, watch};
use uuid::Uuid;

use super::session::{SessionSnapshot, SessionStatus, TerminalSession};
use crate::ToolEventHandler;

/// How long a finished task stays listed before it is pruned, so the model has
/// time to check any remaining output or see its final status in `list`.
const FINISHED_RETENTION: Duration = Duration::from_secs(5 * 60);
/// Hard cap on tracked tasks; overflow evicts the oldest finished ones.
const TERMINAL_CAP: usize = 64;
/// Session-wide output budget. `TERMINAL_CAP` one-megabyte buffers would allow
/// 64 MiB per live session; finished tasks are evicted by age once the retained
/// output of all tasks exceeds this.
const TERMINAL_TOTAL_BYTES: usize = 8 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct TerminalId(String);

impl TerminalId {
    pub fn new() -> Self {
        // Short id: "task-" + first 8 hex chars of a uuid v4. Collision-safe
        // enough for the bounded task map (TERMINAL_CAP = 64).
        let short = Uuid::new_v4().simple().to_string();
        Self(format!("task-{}", &short[..8]))
    }

    pub fn parse(value: &str) -> Result<Self, String> {
        let value = value.trim();
        if value.is_empty() {
            return Err("task_id must not be empty.".to_string());
        }
        Ok(Self(value.to_string()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl Default for TerminalId {
    fn default() -> Self {
        Self::new()
    }
}

impl fmt::Display for TerminalId {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

impl Serialize for TerminalId {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.0)
    }
}

struct TerminalEntry {
    order: u64,
    session: Arc<TerminalSession>,
    operation: Mutex<()>,
    // Interior mutability: entries are shared behind `Arc` with the map.
    finished_since: std::sync::Mutex<Option<Instant>>,
}

/// A process started with `detach = true`. It has no PTY and no terminal
/// session, so nothing here reacts to session shutdown; only an explicit
/// `manage_task kill` or process exit (invisible to us) ends it.
struct DetachedSession {
    order: u64,
    summary: String,
    command: String,
    pid: u32,
    log: PathBuf,
}

pub(crate) struct TerminalTelemetry {
    tool_call_id: String,
    events: Option<ToolEventHandler>,
}

impl TerminalTelemetry {
    pub(crate) fn new(tool_call_id: String, events: Option<ToolEventHandler>) -> Self {
        Self {
            tool_call_id,
            events,
        }
    }
}

pub struct TerminalManager {
    base_cwd: PathBuf,
    environment: HashMap<String, String>,
    next_order: AtomicU64,
    terminals: RwLock<HashMap<TerminalId, Arc<TerminalEntry>>>,
    /// Processes started with `detach = true`: real OS processes outside the
    /// terminal lifecycle, never killed by `shutdown_all`.
    detached: RwLock<HashMap<TerminalId, DetachedSession>>,
    /// Append-only output for detached processes, kept beside other runtime
    /// attachments instead of the daemon's own logs.
    detached_dir: PathBuf,
}

#[derive(Debug, Clone, Serialize)]
pub struct TerminalSnapshot {
    pub terminal_id: TerminalId,
    pub summary: String,
    pub status: &'static str,
    pub exit_code: Option<i32>,
    pub output: String,
    pub command: String,
    pub cwd: PathBuf,
    pub long_task: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub wait_reason: Option<&'static str>,
}

#[derive(Debug, Clone, Serialize)]
pub struct TaskSummary {
    pub task_id: TerminalId,
    pub summary: String,
    pub status: &'static str,
    pub exit_code: Option<i32>,
    pub long_task: bool,
}

impl TerminalManager {
    pub fn new(base_cwd: impl Into<PathBuf>) -> Result<Self> {
        Self::new_with_environment(base_cwd, HashMap::new())
    }

    pub fn new_with_environment(
        base_cwd: impl Into<PathBuf>,
        environment: HashMap<String, String>,
    ) -> Result<Self> {
        let profile_root = std::env::var_os("DWO_PROFILE")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
            .or_else(|| dwo_paths::default_profile_root().ok())
            .unwrap_or_else(std::env::temp_dir);
        Self::new_with_detached_dir(
            base_cwd,
            environment,
            profile_root.join("runtime/attachments/detached"),
        )
    }

    /// Same as [`Self::new_with_environment`], with an explicit directory for
    /// detached process output (tests should not touch the real profile).
    pub fn new_with_detached_dir(
        base_cwd: impl Into<PathBuf>,
        environment: HashMap<String, String>,
        detached_dir: PathBuf,
    ) -> Result<Self> {
        // dunce strips the Windows verbatim prefix (`\\?\`) that
        // std::fs::canonicalize always adds; native Windows children cannot
        // use verbatim/UNC paths as their working directory.
        let base_cwd = dunce::canonicalize(base_cwd.into())?;
        Ok(Self {
            base_cwd,
            environment,
            next_order: AtomicU64::new(1),
            terminals: RwLock::new(HashMap::new()),
            detached: RwLock::new(HashMap::new()),
            detached_dir,
        })
    }

    pub async fn run(
        &self,
        command: String,
        yield_ms: u64,
        timeout_ms: u64,
    ) -> Result<TerminalSnapshot> {
        self.run_task_with_events(
            command.clone(),
            command,
            yield_ms,
            Some(timeout_ms),
            false,
            None,
            None,
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) async fn run_task_with_events(
        &self,
        command: String,
        summary: String,
        yield_ms: u64,
        timeout_ms: Option<u64>,
        long_task: bool,
        telemetry: Option<TerminalTelemetry>,
        wait_interrupt: Option<watch::Receiver<bool>>,
    ) -> Result<TerminalSnapshot> {
        let (tool_call_id, events) = telemetry
            .map(|telemetry| (telemetry.tool_call_id, telemetry.events))
            .unwrap_or_default();
        let cwd = self.base_cwd.clone();
        let terminal_id = TerminalId::new();
        let (session, waiter) = TerminalSession::spawn(
            terminal_id.clone(),
            tool_call_id,
            summary,
            command,
            cwd,
            long_task,
            &self.environment,
            events,
        )
        .await?;
        let order = self.next_order.fetch_add(1, Ordering::Relaxed);
        let entry = Arc::new(TerminalEntry {
            order,
            session: session.clone(),
            operation: Mutex::new(()),
            finished_since: std::sync::Mutex::new(None),
        });
        {
            let mut terminals = self.terminals.write().await;
            terminals.insert(terminal_id, entry.clone());
            prune(&mut terminals);
        }

        if let Some(timeout_ms) = timeout_ms {
            let timeout_session = session.clone();
            tokio::spawn(async move {
                // `wait_for_exit` returns immediately when the child exits, so
                // short-lived commands do not retain the session for the full
                // timeout; otherwise it returns once `timeout_ms` elapses.
                if timeout_ms > 0 {
                    timeout_session.wait_for_exit(timeout_ms).await;
                }
                if timeout_session.is_running() {
                    timeout_session.kill_timeout().await;
                }
            });
        }

        let _operation = entry.operation.lock().await;
        let shortened = wait_or_steer(session.wait_for_exit(yield_ms), wait_interrupt).await;
        Ok(snapshot_after_wait(&session, waiter.finish(), shortened))
    }

    pub async fn wait_until_exit(&self, terminal_id: &TerminalId) -> Result<TerminalSnapshot> {
        let entry = self.entry(terminal_id).await?;
        let waiter = entry.session.begin_wait();
        while !entry.session.is_finished() {
            entry.session.wait_for_exit(60_000).await;
        }
        let snapshot = waiter.finish();
        self.prune_terminals().await;
        Ok(render_snapshot(&entry.session, snapshot))
    }

    pub async fn check(&self, terminal_id: &TerminalId) -> Result<TerminalSnapshot> {
        {
            let detached = self.detached.read().await;
            if let Some(entry) = detached.get(terminal_id) {
                return Ok(TerminalSnapshot {
                    terminal_id: terminal_id.clone(),
                    summary: entry.summary.clone(),
                    status: "running",
                    exit_code: None,
                    output: format!(
                        "detached process pid {} (log: {}). Read that file for output; there is no live terminal.",
                        entry.pid,
                        entry.log.display()
                    ),
                    command: entry.command.clone(),
                    cwd: self.base_cwd.clone(),
                    long_task: true,
                    wait_reason: None,
                });
            }
        }
        let entry = self.entry(terminal_id).await?;
        let _operation = entry.operation.lock().await;
        let snapshot = entry.session.snapshot();
        self.prune_terminals().await;
        Ok(render_snapshot(&entry.session, snapshot))
    }

    pub async fn input(
        &self,
        terminal_id: &TerminalId,
        data: &str,
        yield_ms: u64,
    ) -> Result<TerminalSnapshot> {
        self.input_with_interrupt(terminal_id, data, yield_ms, None)
            .await
    }

    pub(crate) async fn input_with_interrupt(
        &self,
        terminal_id: &TerminalId,
        data: &str,
        yield_ms: u64,
        wait_interrupt: Option<watch::Receiver<bool>>,
    ) -> Result<TerminalSnapshot> {
        let entry = self.entry(terminal_id).await?;
        let _operation = entry.operation.lock().await;
        let waiter = entry.session.begin_wait();
        entry.session.input(data).await?;
        let shortened =
            wait_or_steer(entry.session.wait_after_input(yield_ms), wait_interrupt).await;
        let snapshot = waiter.finish();
        self.prune_terminals().await;
        Ok(snapshot_after_wait(&entry.session, snapshot, shortened))
    }

    /// Start a command that must outlive this client: own session, no PTY,
    /// null stdio. It never enters `terminals`, so neither `shutdown_all` nor
    /// PTY teardown can reach it.
    pub async fn run_detached(&self, command: String, summary: String) -> Result<TerminalSnapshot> {
        let terminal_id = TerminalId::new();
        std::fs::create_dir_all(&self.detached_dir).with_context(|| {
            format!(
                "cannot create detached attachment directory: {}",
                self.detached_dir.display()
            )
        })?;
        let log = self
            .detached_dir
            .join(format!("{}.log", terminal_id.as_str()));
        let pid = super::pty::spawn_detached_task(
            &command,
            &self.base_cwd,
            &self.environment,
            Some(&log),
        )?;
        let order = self.next_order.fetch_add(1, Ordering::Relaxed);
        self.detached.write().await.insert(
            terminal_id.clone(),
            DetachedSession {
                order,
                summary: summary.clone(),
                command: command.clone(),
                pid,
                log: log.clone(),
            },
        );
        Ok(TerminalSnapshot {
            terminal_id,
            summary,
            status: "running",
            exit_code: None,
            output: format!(
                "detached process started: pid {pid}. It runs in its own session without a PTY and is not tied to this client's lifecycle; stop it with manage_task action=kill. Output: {}",
                log.display()
            ),
            command,
            cwd: self.base_cwd.clone(),
            long_task: true,
            wait_reason: None,
        })
    }

    pub async fn kill(&self, terminal_id: &TerminalId) -> Result<TerminalSnapshot> {
        if let Some(entry) = self.detached.write().await.remove(terminal_id) {
            dwo_pty::detached::kill_detached(entry.pid);
            return Ok(TerminalSnapshot {
                terminal_id: terminal_id.clone(),
                summary: entry.summary,
                status: "killed",
                exit_code: None,
                output: format!("detached process {} killed.", entry.pid),
                command: entry.command,
                cwd: self.base_cwd.clone(),
                long_task: true,
                wait_reason: None,
            });
        }
        let entry = self.entry(terminal_id).await?;
        let _operation = entry.operation.lock().await;
        entry.session.kill_by_tool().await?;
        entry.session.finalize_kill().await;
        self.prune_terminals().await;
        Ok(render_snapshot(&entry.session, entry.session.snapshot()))
    }

    /// Whether this manager owns `terminal_id`, either as a live terminal or a
    /// detached process. Ownership is scoped to one session's `ToolManager`, so
    /// a matching id always belongs to the calling session.
    pub async fn contains(&self, terminal_id: &TerminalId) -> bool {
        if self.detached.read().await.contains_key(terminal_id) {
            return true;
        }
        self.terminals.read().await.contains_key(terminal_id)
    }

    pub async fn list_tasks(&self) -> Vec<TaskSummary> {
        self.prune_terminals().await;
        let mut entries: Vec<_> = self.terminals.read().await.values().cloned().collect();
        entries.sort_by_key(|entry| entry.order);
        let mut tasks: Vec<TaskSummary> = entries
            .into_iter()
            .map(|entry| {
                let (status, exit_code) = entry.session.status_and_exit_code();
                TaskSummary {
                    task_id: entry.session.id.clone(),
                    summary: entry.session.summary.clone(),
                    status: status_label(status, exit_code),
                    exit_code,
                    long_task: entry.session.long_task,
                }
            })
            .collect();
        let detached: Vec<_> = self
            .detached
            .read()
            .await
            .iter()
            .map(|(id, entry)| (entry.order, id.clone(), entry.summary.clone()))
            .collect();
        let mut detached: Vec<_> = detached;
        detached.sort_by_key(|(order, _, _)| *order);
        tasks.extend(detached.into_iter().map(|(_, id, summary)| TaskSummary {
            task_id: id,
            summary,
            status: "running",
            exit_code: None,
            long_task: true,
        }));
        tasks
    }

    pub async fn shutdown_all(&self) {
        let entries: Vec<_> = self.terminals.read().await.values().cloned().collect();
        for entry in entries {
            let _operation = entry.operation.lock().await;
            let _ = entry.session.kill_for_shutdown().await;
        }
    }

    async fn entry(&self, terminal_id: &TerminalId) -> Result<Arc<TerminalEntry>> {
        self.terminals
            .read()
            .await
            .get(terminal_id)
            .cloned()
            .ok_or_else(|| anyhow!("task not found: {terminal_id}"))
    }

    async fn prune_terminals(&self) {
        let mut terminals = self.terminals.write().await;
        prune(&mut terminals);
    }
}

/// Drop finished tasks whose output has had time to be checked, and cap the
/// total so long sessions cannot accumulate unbounded buffers. Running tasks
/// are never evicted; a task removed here simply reports "task not found" on
/// later calls, matching the tool contract.
fn prune(terminals: &mut HashMap<TerminalId, Arc<TerminalEntry>>) {
    let now = Instant::now();
    // Stamp the finish time on first observation after exit.
    for entry in terminals.values() {
        if let Ok(mut since) = entry.finished_since.lock()
            && since.is_none()
            && entry.session.is_finished()
        {
            *since = Some(now);
        }
    }
    let mut removable: Vec<TerminalId> = terminals
        .iter()
        .filter(|(_, entry)| {
            entry
                .finished_since
                .lock()
                .ok()
                .and_then(|guard| *guard)
                .is_some_and(|since| now.duration_since(since) >= FINISHED_RETENTION)
        })
        .map(|(id, _)| id.clone())
        .collect();
    let live = terminals.len() - removable.len();
    if live > TERMINAL_CAP {
        // Evict finished tasks beyond the cap, preferring entries whose output
        // has already been consumed, then oldest first.
        let mut candidates: Vec<(TerminalId, Instant, bool)> = terminals
            .iter()
            .filter(|(id, _)| !removable.contains(id))
            .filter_map(|(id, entry)| {
                entry
                    .finished_since
                    .lock()
                    .ok()
                    .and_then(|guard| *guard)
                    .map(|since| (id.clone(), since, entry.session.has_unread()))
            })
            .collect();
        candidates.sort_by_key(|(_, since, has_unread)| (*has_unread, *since));
        let to_evict = live - TERMINAL_CAP;
        for (id, _, _) in candidates.into_iter().take(to_evict) {
            removable.push(id);
        }
    }
    for id in removable {
        terminals.remove(&id);
    }
    evict_for_output_budget(terminals, TERMINAL_TOTAL_BYTES);
}

/// Drop the oldest finished tasks until the retained output fits `budget`.
/// Running tasks are never evicted: their unread output may still be needed.
fn evict_for_output_budget(terminals: &mut HashMap<TerminalId, Arc<TerminalEntry>>, budget: usize) {
    let mut total: usize = terminals
        .values()
        .map(|entry| entry.session.retained_bytes())
        .sum();
    if total <= budget {
        return;
    }
    let mut candidates: Vec<(TerminalId, Instant, bool, usize)> = terminals
        .iter()
        .filter_map(|(id, entry)| {
            let since = entry.finished_since.lock().ok().and_then(|guard| *guard)?;
            Some((
                id.clone(),
                since,
                entry.session.has_unread(),
                entry.session.retained_bytes(),
            ))
        })
        .collect();
    // Consumed and older output goes first, mirroring the count-based cap.
    candidates.sort_by_key(|(_, since, has_unread, _)| (*has_unread, *since));
    for (id, _, _, bytes) in candidates {
        if total <= budget {
            break;
        }
        if terminals.remove(&id).is_some() {
            total = total.saturating_sub(bytes);
        }
    }
}

async fn wait_or_steer(
    wait: impl std::future::Future<Output = ()>,
    wait_interrupt: Option<watch::Receiver<bool>>,
) -> bool {
    let Some(mut interrupt_rx) = wait_interrupt else {
        wait.await;
        return false;
    };
    let cutoff = async move {
        if *interrupt_rx.borrow() {
            return;
        }
        if interrupt_rx
            .wait_for(|interrupted| *interrupted)
            .await
            .is_err()
        {
            std::future::pending::<()>().await;
        }
    };
    tokio::select! {
        biased;
        _ = wait => false,
        _ = cutoff => true,
    }
}

fn snapshot_after_wait(
    session: &TerminalSession,
    snapshot: SessionSnapshot,
    shortened: bool,
) -> TerminalSnapshot {
    let mut snapshot = render_snapshot(session, snapshot);
    if shortened {
        snapshot.wait_reason = Some("user_steer");
    }
    snapshot
}

fn status_label(status: SessionStatus, exit_code: Option<i32>) -> &'static str {
    match status {
        SessionStatus::Running => "running",
        SessionStatus::Killed => "cancelled",
        SessionStatus::TimedOut => "timed_out",
        SessionStatus::Exited if exit_code == Some(0) => "completed",
        SessionStatus::Exited => "error",
    }
}

fn render_snapshot(session: &TerminalSession, snapshot: SessionSnapshot) -> TerminalSnapshot {
    TerminalSnapshot {
        terminal_id: session.id.clone(),
        summary: session.summary.clone(),
        status: status_label(snapshot.status, snapshot.exit_code),
        exit_code: snapshot.exit_code,
        output: snapshot.output,
        command: session.command.clone(),
        cwd: session.cwd.clone(),
        long_task: session.long_task,
        wait_reason: None,
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex as StdMutex;

    use super::*;
    use crate::ToolEvent;
    use dwo_context::shell::Shell;

    fn output_command() -> &'static str {
        "echo done"
    }

    #[tokio::test]
    async fn detached_output_is_captured_in_the_attachment_directory() {
        let dir = tempfile::tempdir().unwrap();
        let attachments = dir.path().join("attachments");
        let manager =
            TerminalManager::new_with_detached_dir(dir.path(), HashMap::new(), attachments.clone())
                .unwrap();

        let started = manager
            .run_detached("echo detached-hello".to_string(), "echo".to_string())
            .await
            .unwrap();
        assert!(started.output.contains("attachments"));

        let mut log_file = None;
        let mut content = String::new();
        for _ in 0..50 {
            log_file = std::fs::read_dir(&attachments)
                .unwrap()
                .filter_map(|entry| entry.ok())
                .map(|entry| entry.path())
                .next();
            content = log_file
                .as_ref()
                .and_then(|path| std::fs::read_to_string(path).ok())
                .unwrap_or_default();
            if content.contains("detached-hello") {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        assert!(
            content.contains("detached-hello"),
            "detached output was not captured in {log_file:?}: {content}"
        );

        // `check` does not stream the file; it points the caller at it.
        let checked = manager.check(&started.terminal_id).await.unwrap();
        assert!(checked.output.contains("attachments"));
        assert!(checked.output.contains("Read that file"));
        let _ = manager.kill(&started.terminal_id).await;
    }

    #[tokio::test]
    async fn task_steer_shortens_run_and_input_without_stopping_process() {
        let dir = tempfile::tempdir().unwrap();
        let manager = TerminalManager::new(dir.path()).unwrap();
        let before = Arc::new(tokio::sync::Notify::new());
        let events: ToolEventHandler = Arc::new({
            let before = before.clone();
            move |event| {
                if matches!(event, ToolEvent::TerminalOutput { data, .. }
                    if String::from_utf8_lossy(&data).contains("STEER_BEFORE"))
                {
                    before.notify_one();
                }
                Box::pin(async {})
            }
        });
        #[cfg(windows)]
        let command = "echo STEER_BEFORE; while (-not (Test-Path -LiteralPath ready.flag)) { Start-Sleep -Milliseconds 50 }; echo STEER_AFTER";
        #[cfg(not(windows))]
        let command =
            "echo STEER_BEFORE; until test -f ready.flag; do sleep 0.05; done; echo STEER_AFTER";

        let (interrupt_tx, interrupt_rx) = watch::channel(false);
        let started = tokio::time::timeout(Duration::from_secs(10), async {
            let (result, ()) = tokio::join!(
                manager.run_task_with_events(
                    command.into(),
                    "Wait for flag".into(),
                    20_000,
                    Some(30_000),
                    false,
                    Some(TerminalTelemetry::new("steer-run".into(), Some(events))),
                    Some(interrupt_rx),
                ),
                async {
                    before.notified().await;
                    interrupt_tx.send_replace(true);
                },
            );
            result.unwrap()
        })
        .await
        .unwrap();
        assert!(started.terminal_id.as_str().starts_with("task-"));
        assert_eq!(started.status, "running");
        assert_eq!(started.exit_code, None);
        assert_eq!(started.wait_reason, Some("user_steer"));
        assert!(started.output.contains("STEER_BEFORE"));

        // `check` is a non-blocking instant snapshot when the task is silent.
        let checked = tokio::time::timeout(
            Duration::from_millis(500),
            manager.check(&started.terminal_id),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(checked.terminal_id, started.terminal_id);
        assert_eq!(checked.status, "running");
        assert_eq!(checked.wait_reason, None);
        assert!(checked.output.is_empty());

        std::fs::write(dir.path().join("ready.flag"), "").unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut collected = String::new();
        while Instant::now() < deadline {
            let snap = manager.check(&started.terminal_id).await.unwrap();
            collected.push_str(&snap.output);
            if snap.status == "completed" {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(collected.contains("STEER_AFTER"), "{collected:?}");
        manager.shutdown_all().await;
    }

    #[tokio::test]
    async fn terminal_steer_keeps_ready_results_unmarked() {
        let (_tx, rx) = watch::channel(true);
        assert!(!wait_or_steer(std::future::ready(()), Some(rx)).await);

        // A disconnected sender that never signalled interrupt is not a steer.
        let (tx, rx) = watch::channel(false);
        drop(tx);
        assert!(!wait_or_steer(tokio::time::sleep(Duration::from_millis(15)), Some(rx)).await);
    }

    #[tokio::test]
    async fn run_returns_output_and_status() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let snapshot = manager
            .run(output_command().to_string(), 5_000, 120_000)
            .await
            .unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(snapshot.output.contains("done"));
    }

    #[tokio::test]
    async fn exit_drains_output_without_a_trailing_newline() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let command = if cfg!(windows) {
            "Write-Host -NoNewline 'tail-without-newline'"
        } else {
            "printf 'tail-without-newline'"
        };
        let snapshot = manager
            .run(command.to_string(), 5_000, 120_000)
            .await
            .unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(snapshot.output.contains("tail-without-newline"));
    }

    #[tokio::test]
    async fn spinner_is_normalized_before_returning_output_to_the_model() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let command = if cfg!(windows) {
            "[Console]::Write('Building app... '); 1..100 | ForEach-Object { [Console]::Write(('\\' + [char]8 + '|' + [char]8 + '/' + [char]8 + '-' + [char]8)) }; [Console]::Write((' ' + [char]8 + 'done' + [char]13 + [char]10)); [Console]::WriteLine('ERROR-MARKER: keep diagnostics')"
        } else {
            "printf 'Building app... '; i=0; while [ $i -lt 100 ]; do printf '\\\\\\b|\\b/\\b-\\b'; i=$((i+1)); done; printf ' \\bdone\\nERROR-MARKER: keep diagnostics\\n'"
        };
        let snapshot = manager.run(command.into(), 10_000, 30_000).await.unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(
            snapshot.output.contains("Building app..."),
            "{:?}",
            snapshot.output
        );
        assert!(snapshot.output.contains("done"), "{:?}", snapshot.output);
        assert!(snapshot.output.contains("ERROR-MARKER: keep diagnostics"));
        assert!(!snapshot.output.contains('\u{8}'));
        assert!(!snapshot.output.contains('\u{1b}'));
        assert!(snapshot.output.len() < 250, "{:?}", snapshot.output);
    }

    #[tokio::test]
    async fn output_larger_than_the_pty_channel_does_not_stall() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let command = if cfg!(windows) {
            "Write-Output ('x' * 1200000); Write-Output 'END-MARKER'"
        } else {
            "printf '%1200000s' '' | tr ' ' x; printf 'END-MARKER'"
        };
        let snapshot = manager
            .run(command.to_string(), 30_000, 120_000)
            .await
            .unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(snapshot.output.contains("output omitted"));
        assert!(snapshot.output.contains("END-MARKER"));
    }

    #[tokio::test]
    async fn output_budget_evicts_oldest_finished_tasks() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let command = if cfg!(windows) {
            "Write-Output ('y' * 40000)"
        } else {
            "printf '%40000s' '' | tr ' ' y"
        };
        for _ in 0..4 {
            let snapshot = manager
                .run(command.to_string(), 30_000, 120_000)
                .await
                .unwrap();
            assert_eq!(snapshot.status, "completed");
        }
        // Stamp finish times the way any listing call does.
        manager.list_tasks().await;
        let mut terminals = manager.terminals.write().await;
        assert_eq!(terminals.len(), 4);
        evict_for_output_budget(&mut terminals, 60_000);
        let retained: usize = terminals
            .values()
            .map(|entry| entry.session.retained_bytes())
            .sum();
        assert!(retained <= 60_000, "retained {retained} bytes");
        assert!(
            !terminals.is_empty(),
            "finished tasks stay editable while they fit the budget"
        );
    }

    #[tokio::test]
    async fn interactive_input_appends_enter_automatically_and_reaches_the_child() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let command = if cfg!(windows) {
            "python -c \"import msvcrt; print('GOT:' + repr(msvcrt.getwch()))\""
        } else {
            "read c; echo GOT:$c"
        };
        let snapshot = manager
            .run(command.to_string(), 1_500, 120_000)
            .await
            .unwrap();
        assert_eq!(snapshot.status, "running");

        let terminal_id = snapshot.terminal_id.clone();
        // Plain command-style input without manual \r or \n!
        let mut output = manager
            .input(&terminal_id, "x", 3_000)
            .await
            .unwrap()
            .output;
        let expected = if cfg!(windows) { "GOT:'x'" } else { "GOT:x" };
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
        while !output.contains(expected) && std::time::Instant::now() < deadline {
            output.push_str(&manager.check(&terminal_id).await.unwrap().output);
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(
            output.contains(expected),
            "interactive input lost: {:?}",
            output
        );
        manager.kill(&terminal_id).await.unwrap();
    }

    #[tokio::test]
    async fn combined_commands_keep_all_output() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let command = if cfg!(windows) {
            "Write-Output 'TEST1'; Write-Output '===SEP==='; Get-ChildItem prompts; Write-Output '===SEP2==='; Get-ChildItem prompts; Write-Output '===SEP3==='; Get-Content prompts/task.md -TotalCount 3"
        } else {
            "printf 'TEST1\\n===SEP===\\n'; ls prompts; printf '===SEP2===\\n'; ls prompts; printf '===SEP3===\\n'; head -3 prompts/task.md"
        };
        let snapshot = manager
            .run(command.to_string(), 10_000, 120_000)
            .await
            .unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(snapshot.output.contains("TEST1"));
        assert!(snapshot.output.contains("===SEP==="));
        assert!(snapshot.output.contains("===SEP2==="));
        assert!(snapshot.output.contains("===SEP3==="));
        assert!(snapshot.output.contains("task.md"));
        assert!(snapshot.output.contains("run_task"));
    }

    #[tokio::test]
    async fn telemetry_streams_open_output_and_exit_in_order() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let recorded = Arc::new(StdMutex::new(Vec::new()));
        let events: ToolEventHandler = Arc::new({
            let recorded = recorded.clone();
            move |event| {
                let recorded = recorded.clone();
                Box::pin(async move {
                    recorded.lock().unwrap().push(event);
                })
            }
        });

        manager
            .run_task_with_events(
                output_command().to_string(),
                "Echo done".to_string(),
                5_000,
                Some(120_000),
                false,
                Some(TerminalTelemetry::new("call-1".to_string(), Some(events))),
                None,
            )
            .await
            .unwrap();

        let events = recorded.lock().unwrap();
        assert!(events.len() >= 3, "incomplete telemetry: {events:?}");
        let (terminal_id, cwd) = match &events[0] {
            ToolEvent::TerminalOpened {
                tool_call_id,
                terminal_id,
                summary,
                cwd,
                ..
            } => {
                assert_eq!(tool_call_id, "call-1");
                assert_eq!(summary, "Echo done");
                (terminal_id, cwd)
            }
            event => panic!("first event was not terminal_opened: {event:?}"),
        };
        assert!(cwd.is_absolute());
        let output = events[1..events.len() - 1]
            .iter()
            .flat_map(|event| match event {
                ToolEvent::TerminalOutput {
                    terminal_id: output_id,
                    data,
                } => {
                    assert_eq!(output_id, terminal_id);
                    data.iter()
                }
                event => panic!("unexpected event between open and exit: {event:?}"),
            })
            .copied()
            .collect::<Vec<_>>();
        assert!(String::from_utf8_lossy(&output).contains("done"));
        assert!(matches!(
            events.last(),
            Some(ToolEvent::TerminalExited {
                terminal_id: exit_id,
                status,
                ..
            }) if exit_id == terminal_id && status == "completed"
        ));
    }

    #[tokio::test]
    async fn check_reads_incremental_output_without_blocking() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        #[cfg(windows)]
        let cmd = "Write-Output 'first'; Start-Sleep -Milliseconds 1200; Write-Output 'second'";
        #[cfg(not(windows))]
        let cmd = "echo first; sleep 1.2; echo second";
        let first = manager.run(cmd.to_string(), 600, 120_000).await.unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut tail = String::new();
        while Instant::now() < deadline {
            let snap = manager.check(&first.terminal_id).await.unwrap();
            tail.push_str(&snap.output);
            if snap.status == "completed" {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(first.output.contains("first") || tail.contains("first"));
        assert!(tail.contains("second"));
        if first.output.contains("first") {
            assert!(!tail.contains("first"));
        }
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_terminal_initializes_every_encoding_as_utf8() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let snapshot = manager
            .run(
                "Write-Output $env:LANG; Write-Output '中文🙂'".to_string(),
                5_000,
                120_000,
            )
            .await
            .unwrap();
        assert!(
            snapshot.output.contains("C.UTF-8"),
            "locale not UTF-8: {:?}",
            snapshot.output
        );
        assert!(snapshot.output.contains("中文🙂"));
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_cmdlet_error_stops_before_later_statements_and_preserves_native_semantics() {
        let dir = tempfile::tempdir().unwrap();
        let target = dir.path().join("keep.txt");
        std::fs::write(&target, "original").unwrap();
        let manager = TerminalManager::new(dir.path()).unwrap();

        // 1. Failing cmdlet stops immediately: later Set-Content must not run,
        // and the process must report a non-zero exit code.
        let failed = manager
            .run(
                "$x = Get-Content -LiteralPath '__missing__.txt'; Set-Content -LiteralPath 'keep.txt' -Value $x"
                    .to_string(),
                10_000,
                120_000,
            )
            .await
            .unwrap();
        assert_eq!(failed.status, "error", "{failed:?}");
        assert_eq!(failed.exit_code, Some(1), "{failed:?}");
        assert_eq!(std::fs::read_to_string(&target).unwrap(), "original");

        // 2. Native commands keep their exact exit code (even with a trailing `# comment`)
        // and `||` fallback chains still run.
        let native_exit = manager
            .run(
                "cmd /c exit 42 # trailing comment".to_string(),
                10_000,
                120_000,
            )
            .await
            .unwrap();
        assert_eq!(native_exit.status, "error", "{native_exit:?}");
        assert_eq!(native_exit.exit_code, Some(42), "{native_exit:?}");

        let fallback = manager
            .run(
                "cmd /c exit 1 || Write-Output 'FALLBACK-OK'".to_string(),
                10_000,
                120_000,
            )
            .await
            .unwrap();
        assert!(
            fallback.output.contains("FALLBACK-OK"),
            "|| fallback did not run: {fallback:?}"
        );

        // 3. Explicit per-cmdlet opt-out and try/catch still succeed cleanly.
        let opt_out = manager
            .run(
                "Get-Content -LiteralPath '__missing__.txt' -ErrorAction SilentlyContinue; try { Get-Content -LiteralPath '__missing__.txt' } catch { Write-Output 'CAUGHT-OK' }"
                    .to_string(),
                10_000,
                120_000,
            )
            .await
            .unwrap();
        assert_eq!(opt_out.status, "completed", "{opt_out:?}");
        assert_eq!(opt_out.exit_code, Some(0), "{opt_out:?}");
        assert!(opt_out.output.contains("CAUGHT-OK"), "{opt_out:?}");
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_missing_parameter_and_confirm_prompts_fail_fast() {
        let dir = tempfile::tempdir().unwrap();
        let nested = dir.path().join("non_empty");
        std::fs::create_dir(&nested).unwrap();
        let marker = nested.join("keep.txt");
        std::fs::write(&marker, "keep").unwrap();
        let manager = TerminalManager::new(dir.path()).unwrap();

        // 1. Missing mandatory `InputObject` (e.g. `ConvertFrom-Json` without
        // pipeline input or bare `echo` / `Write-Output`) must fail immediately
        // instead of hanging on `Supply values for the following parameters:`.
        for cmd in ["ConvertFrom-Json", "echo"] {
            let snapshot = manager.run(cmd.to_string(), 10_000, 30_000).await.unwrap();
            assert_eq!(snapshot.status, "error", "{cmd}: {snapshot:?}");
            assert_eq!(snapshot.exit_code, Some(1), "{cmd}: {snapshot:?}");
            assert!(
                snapshot.output.contains("InputObject"),
                "{cmd} missing InputObject diagnostic: {snapshot:?}"
            );
        }

        // 2. Confirmation prompts (e.g. `Remove-Item` on a non-empty directory
        // without `-Recurse`) must also fail immediately without deleting data.
        let confirm = manager
            .run(
                "Remove-Item -LiteralPath 'non_empty'".to_string(),
                10_000,
                30_000,
            )
            .await
            .unwrap();
        assert_eq!(confirm.status, "error", "{confirm:?}");
        assert_eq!(confirm.exit_code, Some(1), "{confirm:?}");
        assert!(
            confirm.output.contains("NonInteractive"),
            "missing NonInteractive diagnostic: {confirm:?}"
        );
        assert!(marker.exists(), "non-empty directory should not be removed");
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn formatted_tables_do_not_swallow_later_output() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let snapshot = manager
            .run(
                "Get-ChildItem prompts | Select-Object Name, Length; Write-Output 'AFTER-TABLE'"
                    .to_string(),
                10_000,
                120_000,
            )
            .await
            .unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(
            snapshot.output.contains("task.md"),
            "table output lost: {:?}",
            snapshot.output
        );
        assert!(
            snapshot.output.contains("AFTER-TABLE"),
            "later output lost: {:?}",
            snapshot.output
        );
    }

    #[tokio::test]
    async fn pty_input_reaches_the_process_without_manual_newline() {
        #[cfg(windows)]
        let (_home, environment) = {
            let home = tempfile::tempdir().unwrap();
            let path = home.path().to_string_lossy().into_owned();
            let mut environment = std::collections::HashMap::new();
            environment.insert("APPDATA".to_string(), path.clone());
            environment.insert("HOME".to_string(), path.clone());
            environment.insert("USERPROFILE".to_string(), path);
            (home, environment)
        };
        #[cfg(not(windows))]
        let environment = std::collections::HashMap::new();
        let manager =
            TerminalManager::new_with_environment(std::env::current_dir().unwrap(), environment)
                .unwrap();
        let (command, input) = if cfg!(windows) {
            match Shell::detect() {
                Shell::Pwsh(program) => (
                    format!(
                        "& \"{}\" -NoLogo -NoProfile",
                        program.to_string_lossy().replace('\\', "/")
                    ),
                    "Write-Output ('PTY-' + 'OK')".to_string(),
                ),
                Shell::Sh => unreachable!("Windows shell detection returned sh"),
            }
        } else {
            (
                "sh -i".to_string(),
                "printf '\\120\\124\\131\\055\\117\\113\\n'".to_string(),
            )
        };
        let started = manager.run(command, 500, 10_000).await.unwrap();
        assert_eq!(
            started.status, "running",
            "exit={:?}, output={}",
            started.exit_code, started.output
        );
        let mut output = manager
            .input(&started.terminal_id, &input, 2_000)
            .await
            .unwrap()
            .output;
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
        while !output.contains("PTY-OK") && std::time::Instant::now() < deadline {
            output.push_str(&manager.check(&started.terminal_id).await.unwrap().output);
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(output.contains("PTY-OK"), "{output}");
        let _ = manager.kill(&started.terminal_id).await;
    }

    #[tokio::test]
    async fn kill_returns_cancelled_and_drains_output() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let started = manager
            .run("echo before-kill; sleep 30".to_string(), 5_000, 120_000)
            .await
            .unwrap();
        assert!(started.output.contains("before-kill"));
        assert!(manager.contains(&started.terminal_id).await);
        assert!(!manager.contains(&TerminalId::new()).await);
        let killed = manager.kill(&started.terminal_id).await.unwrap();
        assert_eq!(killed.status, "cancelled");
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn kill_terminates_descendant_processes() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let marker = dir.path().join("alive.txt");
        let child_script = dir.path().join("child.ps1");
        let parent_script = dir.path().join("parent.ps1");
        std::fs::write(
            &child_script,
            format!(
                "while ($true) {{ Add-Content -LiteralPath '{}' -Value 'x'; Start-Sleep -Milliseconds 100 }}\n",
                marker.display()
            ),
        )
        .unwrap();
        std::fs::write(
            &parent_script,
            format!(
                "$exe = (Get-Process -Id $PID).Path\n\
                 $p = Start-Process -FilePath $exe -ArgumentList '-NoLogo','-NoProfile','-File','{}' -WindowStyle Hidden -PassThru\n\
                 Start-Sleep -Seconds 60\n",
                child_script.display()
            ),
        )
        .unwrap();

        let started = manager
            .run(format!("& '{}'", parent_script.display()), 3_000, 120_000)
            .await
            .unwrap();
        assert_eq!(started.status, "running");

        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline {
            if std::fs::metadata(&marker).is_ok_and(|metadata| metadata.len() > 0) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let before = std::fs::metadata(&marker)
            .map(|metadata| metadata.len())
            .unwrap_or(0);
        if before == 0 {
            let _ = manager.kill(&started.terminal_id).await;
            panic!("grandchild never started writing");
        }

        manager.kill(&started.terminal_id).await.unwrap();
        tokio::time::sleep(Duration::from_millis(1_000)).await;
        let after = std::fs::metadata(&marker)
            .map(|metadata| metadata.len())
            .unwrap_or(0);
        assert_eq!(after, before, "grandchild survived terminal kill");
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn shutdown_leaves_detached_children_running() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let marker = dir.path().join("alive.txt");
        let child_script = dir.path().join("child.ps1");
        let parent_script = dir.path().join("parent.ps1");
        std::fs::write(
            &child_script,
            format!(
                "for ($i = 0; $i -lt 40; $i++) {{ Add-Content -LiteralPath '{}' -Value 'x'; Start-Sleep -Milliseconds 100 }}\n",
                marker.display()
            ),
        )
        .unwrap();
        std::fs::write(
            &parent_script,
            format!(
                "$exe = (Get-Process -Id $PID).Path\n\
                 Start-Process -FilePath $exe -ArgumentList '-NoLogo','-NoProfile','-File','{}' -WindowStyle Hidden\n\
                 Start-Sleep -Seconds 60\n",
                child_script.display()
            ),
        )
        .unwrap();

        manager
            .run(format!("& '{}'", parent_script.display()), 3_000, 120_000)
            .await
            .unwrap();
        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline {
            if std::fs::metadata(&marker).is_ok_and(|metadata| metadata.len() > 0) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let before = std::fs::metadata(&marker)
            .map(|metadata| metadata.len())
            .unwrap_or(0);
        if before == 0 {
            manager.shutdown_all().await;
            panic!("detached child never started writing");
        }

        manager.shutdown_all().await;
        tokio::time::sleep(Duration::from_millis(800)).await;
        let after = std::fs::metadata(&marker)
            .map(|metadata| metadata.len())
            .unwrap_or(0);
        assert!(
            after > before,
            "detached child was killed by daemon shutdown"
        );
    }

    #[tokio::test]
    async fn list_tasks_returns_summaries_in_order_and_keeps_unread_output() {
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let first = manager
            .run_task_with_events(
                "echo first-done".into(),
                "First task".into(),
                5_000,
                Some(30_000),
                false,
                None,
                None,
            )
            .await
            .unwrap();
        let second = manager
            .run_task_with_events(
                "sleep 0.5; echo later".into(),
                "Second long task".into(),
                100,
                None,
                true,
                None,
                None,
            )
            .await
            .unwrap();
        let listed = manager.list_tasks().await;
        assert_eq!(listed.len(), 2);
        assert_eq!(listed[0].task_id, first.terminal_id);
        assert_eq!(listed[0].summary, "First task");
        assert_eq!(listed[0].status, "completed");
        assert!(!listed[0].long_task);
        assert_eq!(listed[1].task_id, second.terminal_id);
        assert_eq!(listed[1].summary, "Second long task");
        assert!(listed[1].long_task);

        let deadline = Instant::now() + Duration::from_secs(5);
        let mut collected = String::new();
        while Instant::now() < deadline {
            let snap = manager.check(&second.terminal_id).await.unwrap();
            collected.push_str(&snap.output);
            if snap.status == "completed" {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(collected.contains("later"));
    }

    #[tokio::test]
    async fn slow_telemetry_consumer_preserves_burst_output_through_exit() {
        use std::sync::atomic::AtomicUsize;
        let manager = TerminalManager::new(std::env::current_dir().unwrap()).unwrap();
        let bytes = Arc::new(AtomicUsize::new(0));
        let tail = Arc::new(StdMutex::new(Vec::new()));
        let events: ToolEventHandler = Arc::new({
            let bytes = bytes.clone();
            let tail = tail.clone();
            move |event| {
                let bytes = bytes.clone();
                let tail = tail.clone();
                Box::pin(async move {
                    if let ToolEvent::TerminalOutput { data, .. } = event {
                        tokio::time::sleep(Duration::from_millis(150)).await;
                        bytes.fetch_add(data.len(), Ordering::Relaxed);
                        let mut tail = tail.lock().unwrap();
                        tail.extend_from_slice(&data);
                        if tail.len() > 16 {
                            let excess = tail.len() - 16;
                            tail.drain(..excess);
                        }
                    }
                })
            }
        });
        #[cfg(windows)]
        let command = "[Console]::Write(('x' * 262144)); [Console]::Write('TAIL')";
        #[cfg(not(windows))]
        let command = "printf '%0262144dTAIL' 0";
        let snapshot = manager
            .run_task_with_events(
                command.into(),
                "Burst".into(),
                30_000,
                Some(45_000),
                false,
                Some(TerminalTelemetry::new("burst".into(), Some(events))),
                None,
            )
            .await
            .unwrap();
        assert_eq!(snapshot.status, "completed");
        assert!(bytes.load(Ordering::Relaxed) >= 262148);
        assert!(
            tail.lock()
                .unwrap()
                .windows(4)
                .any(|bytes| bytes == b"TAIL")
        );
        manager.shutdown_all().await;
    }

    #[tokio::test]
    async fn background_exit_emits_remaining_unread_output_once_and_never_on_foreground_or_kill() {
        let dir = tempfile::tempdir().unwrap();
        let manager = TerminalManager::new(dir.path()).unwrap();
        let bg_events = Arc::new(StdMutex::new(Vec::new()));
        let bg_notify = Arc::new(tokio::sync::Notify::new());
        let events: ToolEventHandler = Arc::new({
            let bg_events = bg_events.clone();
            let bg_notify = bg_notify.clone();
            move |event| {
                let bg_events = bg_events.clone();
                let bg_notify = bg_notify.clone();
                Box::pin(async move {
                    if let ToolEvent::BackgroundTerminalExited { .. } = &event {
                        bg_events.lock().unwrap().push(event);
                        bg_notify.notify_waiters();
                    }
                })
            }
        });

        // 1. Foreground exit: observed by run_task_with_events, so no background event.
        let fg = manager
            .run_task_with_events(
                output_command().to_string(),
                "Foreground".into(),
                5_000,
                Some(30_000),
                false,
                Some(TerminalTelemetry::new("fg".into(), Some(events.clone()))),
                None,
            )
            .await
            .unwrap();
        assert_eq!(fg.status, "completed");
        tokio::time::sleep(Duration::from_millis(100)).await;
        assert!(bg_events.lock().unwrap().is_empty());

        // 2. Background natural exit: first chunk returned in tool result, remaining chunk delivered on exit.
        #[cfg(windows)]
        let bg_cmd = "echo BG_FIRST; while (-not (Test-Path -LiteralPath finish.flag)) { Start-Sleep -Milliseconds 50 }; echo BG_SECOND";
        #[cfg(not(windows))]
        let bg_cmd =
            "echo BG_FIRST; until test -f finish.flag; do sleep 0.05; done; echo BG_SECOND";

        let started = manager
            .run_task_with_events(
                bg_cmd.into(),
                "Background task".into(),
                800,
                Some(30_000),
                false,
                Some(TerminalTelemetry::new("bg".into(), Some(events.clone()))),
                None,
            )
            .await
            .unwrap();
        assert_eq!(started.status, "running");

        std::fs::write(dir.path().join("finish.flag"), "").unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let notified = bg_notify.notified();
                tokio::pin!(notified);
                notified.as_mut().enable();
                if !bg_events.lock().unwrap().is_empty() {
                    break;
                }
                notified.await;
            }
        })
        .await
        .unwrap();

        let captured = bg_events.lock().unwrap().clone();
        assert_eq!(captured.len(), 1);
        match &captured[0] {
            ToolEvent::BackgroundTerminalExited {
                terminal_id,
                summary,
                status,
                exit_code,
                timed_out,
                output,
                ..
            } => {
                assert_eq!(terminal_id, started.terminal_id.as_str());
                assert_eq!(summary, "Background task");
                assert_eq!(status, "completed");
                assert_eq!(*exit_code, Some(0));
                assert!(!timed_out);
                assert!(
                    output.contains("BG_SECOND"),
                    "missing unread tail: {output:?}"
                );
                if started.output.contains("BG_FIRST") {
                    assert!(
                        !output.contains("BG_FIRST"),
                        "already-read prefix repeated: {output:?}"
                    );
                }
            }
            other => panic!("unexpected event: {other:?}"),
        }

        // Subsequent check sees finished status without repeating output already delivered.
        let checked = manager.check(&started.terminal_id).await.unwrap();
        assert_eq!(checked.status, "completed");
        assert!(
            checked.output.is_empty(),
            "output repeated on check: {:?}",
            checked.output
        );

        // 3. Explicit tool kill: never emits BackgroundTerminalExited.
        bg_events.lock().unwrap().clear();
        let killed_start = manager
            .run_task_with_events(
                "sleep 30".into(),
                "Kill me".into(),
                300,
                Some(30_000),
                false,
                Some(TerminalTelemetry::new("kill".into(), Some(events.clone()))),
                None,
            )
            .await
            .unwrap();
        assert_eq!(killed_start.status, "running");
        let killed = manager.kill(&killed_start.terminal_id).await.unwrap();
        assert_eq!(killed.status, "cancelled");
        tokio::time::sleep(Duration::from_millis(150)).await;
        assert!(bg_events.lock().unwrap().is_empty());

        // 4. Background timeout: emits BackgroundTerminalExited with timed_out = true.
        let timed_start = manager
            .run_task_with_events(
                "echo WILL_TIMEOUT; sleep 30".into(),
                "Will timeout".into(),
                300,
                Some(1_200),
                false,
                Some(TerminalTelemetry::new(
                    "timeout".into(),
                    Some(events.clone()),
                )),
                None,
            )
            .await
            .unwrap();
        assert_eq!(timed_start.status, "running");
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let notified = bg_notify.notified();
                tokio::pin!(notified);
                notified.as_mut().enable();
                if !bg_events.lock().unwrap().is_empty() {
                    break;
                }
                notified.await;
            }
        })
        .await
        .unwrap();
        let captured = bg_events.lock().unwrap().clone();
        assert_eq!(captured.len(), 1);
        assert!(matches!(
            &captured[0],
            ToolEvent::BackgroundTerminalExited {
                terminal_id,
                status,
                timed_out: true,
                ..
            } if terminal_id == timed_start.terminal_id.as_str() && status == "timed_out"
        ));

        // 5. shutdown_all: never emits BackgroundTerminalExited.
        bg_events.lock().unwrap().clear();
        let shut_start = manager
            .run_task_with_events(
                "sleep 30".into(),
                "Shutdown".into(),
                300,
                Some(30_000),
                false,
                Some(TerminalTelemetry::new("shut".into(), Some(events))),
                None,
            )
            .await
            .unwrap();
        assert_eq!(shut_start.status, "running");
        manager.shutdown_all().await;
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(bg_events.lock().unwrap().is_empty());
    }
}
