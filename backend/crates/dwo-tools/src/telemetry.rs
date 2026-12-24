use std::path::PathBuf;
use std::sync::Arc;

use crate::file_edit::PatchChange;

#[derive(Debug, Clone)]
pub enum ToolEvent {
    TerminalOpened {
        tool_call_id: String,
        terminal_id: String,
        summary: String,
        command: String,
        cwd: PathBuf,
    },
    TerminalOutput {
        terminal_id: String,
        data: Vec<u8>,
    },
    TerminalExited {
        terminal_id: String,
        exit_code: Option<i32>,
        status: String,
    },
    /// Emitted once after `TerminalExited` when a task finishes or times out
    /// in the background without any active tool call waiting to return its
    /// final result.
    BackgroundTerminalExited {
        terminal_id: String,
        summary: String,
        command: String,
        cwd: PathBuf,
        exit_code: Option<i32>,
        status: String,
        timed_out: bool,
        output: String,
    },
    FileRead {
        tool_call_id: String,
        path: PathBuf,
    },
    FileChanged {
        tool_call_id: String,
        changes: Vec<PatchChange>,
        patch: String,
    },
}

pub type ToolEventHandler = Arc<
    dyn Fn(ToolEvent) -> std::pin::Pin<Box<dyn std::future::Future<Output = ()> + Send>>
        + Send
        + Sync,
>;
