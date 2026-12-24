use std::collections::HashMap;
use std::path::Path;

use anyhow::Result;
use dwo_pty::{ProcessHandle, SpawnedProcess, TerminalSize};
use tokio::sync::{mpsc, oneshot};

use super::environment;

pub(crate) struct PtyProcess {
    handle: ProcessHandle,
}

pub(crate) struct SpawnedPty {
    pub process: PtyProcess,
    pub stdout_rx: mpsc::Receiver<Vec<u8>>,
    pub exit_rx: oneshot::Receiver<i32>,
}

impl PtyProcess {
    pub async fn spawn(
        command: &str,
        cwd: &Path,
        environment_overrides: &HashMap<String, String>,
        tool_call_id: Option<&str>,
    ) -> Result<SpawnedPty> {
        let ShellInvocation {
            program,
            args,
            environment: shell_environment,
        } = shell_invocation(command);
        let mut environment = environment::current();
        environment.extend(environment_overrides.clone());
        // Shell defaults win over caller overrides: the model boundary decodes
        // terminal output as UTF-8, so the wrapper must guarantee it.
        environment.extend(shell_environment);
        let spawned = dwo_pty::spawn_pty_process(
            &program,
            &args,
            cwd,
            &environment,
            &None,
            TerminalSize {
                rows: 24,
                cols: 120,
            },
        )
        .await?;
        // Attribute this terminal tree to its session so the daemon can resolve
        // a caller's identity from process ancestry instead of trusting an
        // environment variable the agent can rewrite.
        #[cfg(windows)]
        if let (Some(session_id), Some(job)) = (
            environment_overrides.get("DWO_SESSION_ID"),
            spawned.job.clone(),
        ) {
            dwo_pty::identity::register_session_job(session_id, tool_call_id, job);
        }
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        if let (Some(session_id), Some(root_pid)) = (
            environment_overrides.get("DWO_SESSION_ID"),
            spawned.root_pid,
        ) {
            dwo_pty::identity::register_session_pid(session_id, tool_call_id, root_pid);
        }
        #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
        let _ = tool_call_id;
        Ok(Self::from_spawned(spawned))
    }

    fn from_spawned(spawned: SpawnedProcess) -> SpawnedPty {
        let SpawnedProcess {
            session,
            stdout_rx,
            exit_rx,
            ..
        } = spawned;
        SpawnedPty {
            process: Self { handle: session },
            stdout_rx,
            exit_rx,
        }
    }

    pub async fn write(&self, data: &[u8]) -> Result<()> {
        self.handle
            .writer_sender()
            .send(data.to_vec())
            .await
            .map_err(|_| anyhow::anyhow!("terminal input channel is closed"))
    }

    pub fn kill(&self) {
        self.handle.request_terminate();
    }

    pub fn kill_tree(&self) {
        self.handle.request_terminate_tree();
    }

    pub fn exit_code(&self) -> Option<i32> {
        self.handle.exit_code()
    }

    pub fn shutdown_readers(&self) {
        self.handle.shutdown_readers();
    }
}

/// Spawn a command that must survive the session that started it.
///
/// The wrapper shell is the same one `run_task` uses, but the child gets its
/// own session, no PTY, and null stdio, so neither closing the PTY nor killing
/// this session's process group can reach it.
pub(crate) fn spawn_detached_task(
    command: &str,
    cwd: &Path,
    environment_overrides: &HashMap<String, String>,
    log: Option<&Path>,
) -> Result<u32> {
    let ShellInvocation {
        program,
        args,
        environment: shell_environment,
    } = shell_invocation(command);
    let mut environment = environment::current();
    environment.extend(environment_overrides.clone());
    environment.extend(shell_environment);
    let detached = dwo_pty::detached::spawn_detached(&program, &args, cwd, &environment, log)?;
    Ok(detached.pid)
}

/// The wrapper a user command is executed through, resolved per platform.
struct ShellInvocation {
    program: String,
    args: Vec<String>,
    /// Extra environment variables the shell needs for UTF-8 output.
    environment: Vec<(String, String)>,
}

fn shell_invocation(command: &str) -> ShellInvocation {
    #[cfg(windows)]
    {
        windows_shell_invocation(command)
    }
    #[cfg(not(windows))]
    {
        ShellInvocation {
            program: "sh".to_string(),
            args: vec!["-c".to_string(), command.to_string()],
            environment: Vec::new(),
        }
    }
}

/// Inlined before every PowerShell command:
/// - Sets UTF-8 across the console and pipeline so non-ASCII output is not
///   mangled by the OEM code page.
/// - Sets `$ErrorActionPreference = 'Stop'` right before the user command so a
///   failing cmdlet aborts immediately (and exits non-zero) instead of silently
///   continuing into later statements with empty/null results. Native commands
///   keep their normal exit-code semantics (`$PSNativeCommandUseErrorActionPreference`
///   stays off so `||`, `rg`, `git diff --quiet`, and exact exit codes keep working).
#[cfg(windows)]
const PWSH_SETUP: &str = concat!(
    "chcp 65001 > $null; ",
    "$utf8 = [System.Text.UTF8Encoding]::new(); ",
    "[Console]::OutputEncoding = $utf8; ",
    "$OutputEncoding = $utf8; ",
    "$ErrorActionPreference = 'Stop'; ",
);

#[cfg(windows)]
fn windows_shell_invocation(command: &str) -> ShellInvocation {
    // Keep the shell and native children on UTF-8 even when the daemon
    // inherited no locale settings.
    let utf8_environment = vec![
        ("LANG".to_string(), "C.UTF-8".to_string()),
        ("LC_ALL".to_string(), "C.UTF-8".to_string()),
    ];
    match dwo_context::shell::Shell::detect() {
        dwo_context::shell::Shell::Pwsh(program) => ShellInvocation {
            program: program.display().to_string(),
            // `-NonInteractive` prevents the outer `pwsh` host from blocking on
            // missing-parameter prompts (`Supply values for InputObject:`),
            // confirmation prompts, or `Read-Host` until the task timeout;
            // ConPTY stdin remains open for interactive child processes.
            // `exit` truncates pending formatted output: object tables render
            // asynchronously and would be lost together with every later
            // write. End the script naturally and set the process exit code
            // instead, separated by a newline so a trailing `# comment` in
            // `command` cannot swallow `SetShouldExit`.
            args: vec![
                "-NoLogo".to_string(),
                "-NoProfile".to_string(),
                "-NonInteractive".to_string(),
                "-ExecutionPolicy".to_string(),
                "Bypass".to_string(),
                "-Command".to_string(),
                format!("{PWSH_SETUP}{command}\n$host.SetShouldExit([int]$LASTEXITCODE)"),
            ],
            environment: utf8_environment,
        },
        dwo_context::shell::Shell::Sh => unreachable!("Windows shell detection returned sh"),
    }
}
