use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use tokio::sync::{Notify, mpsc, oneshot};
use tokio::time::Instant;

use super::TerminalId;
use super::pipeline::OutputPipeline;
use super::pty::PtyProcess;
use super::transcript::TerminalTranscript;
use crate::{ToolEvent, ToolEventHandler};

const INPUT_SETTLE_QUIET: Duration = Duration::from_millis(150);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum SessionStatus {
    Running,
    Exited,
    Killed,
    TimedOut,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum KillReason {
    ToolKill,
    Timeout,
    Shutdown,
}

struct SessionState {
    pipeline: OutputPipeline,
    output: TerminalTranscript,
    status: SessionStatus,
    kill_reason: Option<KillReason>,
    finished: bool,
    exit_code: Option<i32>,
    active_waiters: usize,
    exit_delivered: bool,
}

pub(super) struct WaiterGuard {
    session: Arc<TerminalSession>,
    active: bool,
}

impl WaiterGuard {
    pub(super) fn finish(mut self) -> SessionSnapshot {
        self.active = false;
        self.session.finish_wait()
    }
}

impl Drop for WaiterGuard {
    fn drop(&mut self) {
        if self.active {
            let mut state = lock(&self.session.state);
            state.active_waiters = state.active_waiters.saturating_sub(1);
        }
    }
}

pub(super) struct TerminalSession {
    pub id: TerminalId,
    pub summary: String,
    pub command: String,
    pub cwd: PathBuf,
    pub long_task: bool,
    events: Option<ToolEventHandler>,
    state: Mutex<SessionState>,
    output_notify: Notify,
    state_notify: Notify,
    pty: PtyProcess,
}

#[derive(Debug)]
pub(super) struct SessionSnapshot {
    pub status: SessionStatus,
    pub exit_code: Option<i32>,
    pub output: String,
}

pub(super) fn normalize_line_input(input: &str) -> String {
    let normalized = input.replace("\r\n", "\n").replace('\r', "\n");
    if normalized.ends_with('\n') {
        normalized
    } else {
        format!("{normalized}\n")
    }
}

impl TerminalSession {
    pub async fn spawn(
        id: TerminalId,
        tool_call_id: String,
        summary: String,
        command: String,
        cwd: PathBuf,
        long_task: bool,
        environment: &HashMap<String, String>,
        events: Option<ToolEventHandler>,
    ) -> Result<(Arc<Self>, WaiterGuard)> {
        let tool_call = (!tool_call_id.is_empty()).then_some(tool_call_id.as_str());
        let spawned = PtyProcess::spawn(&command, &cwd, environment, tool_call).await?;
        let session = Arc::new(Self {
            id,
            summary,
            command,
            cwd,
            long_task,
            events: events.clone(),
            state: Mutex::new(SessionState {
                pipeline: OutputPipeline::default(),
                output: TerminalTranscript::default(),
                status: SessionStatus::Running,
                kill_reason: None,
                finished: false,
                exit_code: None,
                active_waiters: 1,
                exit_delivered: false,
            }),
            output_notify: Notify::new(),
            state_notify: Notify::new(),
            pty: spawned.process,
        });
        let waiter = WaiterGuard {
            session: session.clone(),
            active: true,
        };
        if let Some(events) = events {
            events(ToolEvent::TerminalOpened {
                tool_call_id,
                terminal_id: session.id.to_string(),
                summary: session.summary.clone(),
                command: session.command.clone(),
                cwd: session.cwd.clone(),
            })
            .await;
        }
        spawn_pump(session.clone(), spawned.stdout_rx, spawned.exit_rx);
        Ok((session, waiter))
    }

    pub fn begin_wait(self: &Arc<Self>) -> WaiterGuard {
        let mut state = lock(&self.state);
        state.active_waiters = state.active_waiters.saturating_add(1);
        drop(state);
        WaiterGuard {
            session: self.clone(),
            active: true,
        }
    }

    fn finish_wait(&self) -> SessionSnapshot {
        let mut state = lock(&self.state);
        state.active_waiters = state.active_waiters.saturating_sub(1);
        let output = state.output.take_unread();
        if state.finished {
            state.exit_delivered = true;
            state.output.release_finished_storage();
        }
        SessionSnapshot {
            status: state.status,
            exit_code: state.exit_code,
            output,
        }
    }

    pub async fn input(&self, data: &str) -> Result<()> {
        if lock(&self.state).status != SessionStatus::Running {
            bail!("task is not running");
        }
        let normalized = normalize_line_input(data);
        self.pty
            .write(normalized.as_bytes())
            .await
            .context("write task input")?;
        Ok(())
    }

    pub async fn kill_for_shutdown(&self) -> Result<()> {
        self.kill_with(false, KillReason::Shutdown).await
    }

    pub async fn kill_by_tool(&self) -> Result<()> {
        self.kill_with(true, KillReason::ToolKill).await
    }

    pub async fn kill_timeout(&self) {
        let _ = self.kill_with(true, KillReason::Timeout).await;
        self.finalize_kill().await;
    }

    async fn kill_with(&self, tree: bool, reason: KillReason) -> Result<()> {
        let should_kill_pty = {
            let mut state = lock(&self.state);
            if reason == KillReason::Shutdown {
                state.kill_reason = Some(KillReason::Shutdown);
            }
            if state.finished || state.status != SessionStatus::Running {
                false
            } else {
                state.kill_reason = Some(reason);
                state.status = match reason {
                    KillReason::Timeout => SessionStatus::TimedOut,
                    KillReason::ToolKill | KillReason::Shutdown => SessionStatus::Killed,
                };
                true
            }
        };
        if !should_kill_pty {
            return Ok(());
        }
        self.state_notify.notify_waiters();
        if tree {
            self.pty.kill_tree();
        } else {
            self.pty.kill();
        }
        Ok(())
    }

    pub async fn finalize_kill(&self) {
        self.wait_for_exit(2_000).await;
        if !self.is_finished() {
            // The shell is gone but a descendant still owns the ConPTY output
            // pipe. Closing the pseudoconsole terminates everything attached
            // to it, so a killed terminal cannot keep streaming forever.
            self.pty.shutdown_readers();
            self.mark_exited(self.pty.exit_code()).await;
        }
    }

    pub fn was_killed(&self) -> bool {
        matches!(
            lock(&self.state).status,
            SessionStatus::Killed | SessionStatus::TimedOut
        )
    }

    /// Wait up to `yield_ms` for output or exit after sending stdin. Once
    /// output starts arriving (such as PTY keystroke echo), coalesce briefly so
    /// the child's immediate response lands in the same snapshot.
    pub async fn wait_after_input(&self, yield_ms: u64) {
        let deadline = Instant::now() + Duration::from_millis(yield_ms.max(1));
        loop {
            let state_notified = self.state_notify.notified();
            let output_notified = self.output_notify.notified();
            tokio::pin!(state_notified);
            tokio::pin!(output_notified);
            state_notified.as_mut().enable();
            output_notified.as_mut().enable();
            if self.is_finished() {
                return;
            }
            if self.has_unread() {
                break;
            }
            tokio::select! {
                _ = &mut output_notified => break,
                _ = &mut state_notified => {}
                _ = tokio::time::sleep_until(deadline) => return,
            }
        }
        loop {
            let state_notified = self.state_notify.notified();
            let output_notified = self.output_notify.notified();
            tokio::pin!(state_notified);
            tokio::pin!(output_notified);
            state_notified.as_mut().enable();
            output_notified.as_mut().enable();
            if self.is_finished() {
                return;
            }
            let now = Instant::now();
            if now >= deadline {
                return;
            }
            let quiet = (now + INPUT_SETTLE_QUIET).min(deadline);
            tokio::select! {
                _ = &mut output_notified => {}
                _ = &mut state_notified => {}
                _ = tokio::time::sleep_until(quiet) => return,
            }
        }
    }

    pub async fn wait_for_exit(&self, yield_ms: u64) {
        let deadline = Instant::now() + Duration::from_millis(yield_ms.max(1));
        loop {
            let state_notified = self.state_notify.notified();
            tokio::pin!(state_notified);
            state_notified.as_mut().enable();
            if self.is_finished() {
                return;
            }
            tokio::select! {
                _ = &mut state_notified => {}
                _ = tokio::time::sleep_until(deadline) => return,
            }
        }
    }

    pub fn snapshot(&self) -> SessionSnapshot {
        let mut state = lock(&self.state);
        let output = state.output.take_unread();
        if state.finished {
            state.exit_delivered = true;
            state.output.release_finished_storage();
        }
        SessionSnapshot {
            status: state.status,
            exit_code: state.exit_code,
            output,
        }
    }

    pub fn status_and_exit_code(&self) -> (SessionStatus, Option<i32>) {
        let state = lock(&self.state);
        (state.status, state.exit_code)
    }

    pub fn is_running(&self) -> bool {
        !self.is_finished()
    }

    pub fn is_finished(&self) -> bool {
        lock(&self.state).finished
    }

    pub fn has_unread(&self) -> bool {
        let state = lock(&self.state);
        state.output.has_unread()
    }

    pub(super) fn retained_bytes(&self) -> usize {
        let state = lock(&self.state);
        state.output.retained_bytes()
    }

    async fn push_output(&self, bytes: &[u8]) {
        let processed = {
            let mut state = lock(&self.state);
            let processed = state.pipeline.process(bytes);
            if !processed.model.is_empty() {
                state.output.push(&processed.model);
            }
            processed
        };
        if processed.display.is_empty() {
            return;
        }
        if let Some(events) = &self.events {
            events(ToolEvent::TerminalOutput {
                terminal_id: self.id.to_string(),
                data: processed.display,
            })
            .await;
        }
        self.output_notify.notify_one();
    }

    async fn mark_exited(&self, exit_code: Option<i32>) {
        let (status, trailing, background) = {
            let mut state = lock(&self.state);
            if state.finished {
                return;
            }
            state.finished = true;
            let trailing = state.pipeline.finish();
            if !trailing.model.is_empty() {
                state.output.push(&trailing.model);
            }
            if state.status == SessionStatus::Running {
                state.status = SessionStatus::Exited;
            }
            state.exit_code = exit_code;
            let status = match state.status {
                SessionStatus::Killed => "cancelled",
                SessionStatus::TimedOut => "timed_out",
                SessionStatus::Exited if exit_code == Some(0) => "completed",
                SessionStatus::Exited => "error",
                SessionStatus::Running => "error",
            };
            let should_notify = self.events.is_some()
                && state.active_waiters == 0
                && !state.exit_delivered
                && matches!(state.kill_reason, None | Some(KillReason::Timeout));
            let background = if should_notify {
                state.exit_delivered = true;
                Some((
                    state.status == SessionStatus::TimedOut,
                    state.output.take_unread(),
                ))
            } else {
                None
            };
            (status.to_string(), trailing, background)
        };
        if !trailing.display.is_empty() {
            if let Some(events) = &self.events {
                events(ToolEvent::TerminalOutput {
                    terminal_id: self.id.to_string(),
                    data: trailing.display,
                })
                .await;
            }
            self.output_notify.notify_one();
        }
        if let Some(events) = &self.events {
            events(ToolEvent::TerminalExited {
                terminal_id: self.id.to_string(),
                exit_code,
                status: status.clone(),
            })
            .await;
        }
        self.state_notify.notify_waiters();
        if let (Some((timed_out, output)), Some(events)) = (background, &self.events) {
            events(ToolEvent::BackgroundTerminalExited {
                terminal_id: self.id.to_string(),
                summary: self.summary.clone(),
                command: self.command.clone(),
                cwd: self.cwd.clone(),
                exit_code,
                status,
                timed_out,
                output,
            })
            .await;
        }
    }
}

fn spawn_pump(
    session: Arc<TerminalSession>,
    mut stdout_rx: mpsc::Receiver<Vec<u8>>,
    mut exit_rx: oneshot::Receiver<i32>,
) {
    tokio::spawn(async move {
        let mut stdout_open = true;
        let exit_code = loop {
            tokio::select! {
                biased;
                result = &mut exit_rx => break result.ok(),
                output = stdout_rx.recv(), if stdout_open => match output {
                    Some(bytes) => session.push_output(&bytes).await,
                    None => stdout_open = false,
                },
            }
        };
        let drain_grace = if session.was_killed() {
            Duration::from_millis(500)
        } else {
            Duration::from_secs(10)
        };
        let drain_deadline = Instant::now() + drain_grace;
        while stdout_open {
            tokio::select! {
                output = stdout_rx.recv(), if stdout_open => match output {
                    Some(bytes) => session.push_output(&bytes).await,
                    None => stdout_open = false,
                },
                _ = tokio::time::sleep(Duration::from_secs(1)) => break,
                _ = tokio::time::sleep_until(drain_deadline) => break,
            }
        }
        session.pty.shutdown_readers();
        session.mark_exited(exit_code).await;
    });
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().expect("terminal session mutex poisoned")
}
