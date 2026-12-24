//! Static system-prompt fragments for tool usage guidance. Daemon feature
//! prompts (subsessions, schedule, channels) live in `dwo-agent-service`.

pub const COMMON: &str = include_str!("../prompts/common.md");
pub const TASK: &str = include_str!("../prompts/task.md");
pub const REST: &str = include_str!("../prompts/rest.md");
pub const REST_SUBAGENT: &str = include_str!("../prompts/rest_subagent.md");
pub const READ_FILE: &str = include_str!("../prompts/read_file.md");
pub const FILE_EDIT: &str = include_str!("../prompts/file_edit.md");
pub const TODO: &str = include_str!("../prompts/todo.md");

pub fn tools() -> String {
    format!(
        "{}\n\n{}\n\n{}\n\n{}\n\n{}\n\n{}",
        COMMON.trim(),
        TASK.trim(),
        REST.trim(),
        READ_FILE.trim(),
        FILE_EDIT.trim(),
        TODO.trim()
    )
}

pub fn subagent_tools(readonly: bool) -> String {
    if readonly {
        format!(
            "{}\n\n{}\n\n{}\n\n{}",
            COMMON.trim(),
            TASK.trim(),
            REST_SUBAGENT.trim(),
            READ_FILE.trim(),
        )
    } else {
        format!(
            "{}\n\n{}\n\n{}\n\n{}\n\n{}",
            COMMON.trim(),
            TASK.trim(),
            REST_SUBAGENT.trim(),
            READ_FILE.trim(),
            FILE_EDIT.trim(),
        )
    }
}
