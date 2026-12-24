pub use dwo_protocol::SessionMode;

use crate::call::{ManageTaskArgs, ToolCall};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Authorization {
    Allow,
    Confirm,
}

#[derive(Debug, Clone, Default)]
pub struct ToolPolicyEngine;

impl ToolPolicyEngine {
    pub fn new() -> Self {
        Self
    }

    pub fn authorize(&self, mode: SessionMode, call: &ToolCall) -> Authorization {
        match call {
            ToolCall::RunTask(args) => self.authorize_command(mode, &args.command),
            ToolCall::ManageTask(ManageTaskArgs::Input { input, .. }) => {
                self.authorize_command(mode, input)
            }
            ToolCall::ManageTask(
                ManageTaskArgs::List | ManageTaskArgs::Check { .. } | ManageTaskArgs::Kill { .. },
            ) => Authorization::Allow,
            ToolCall::ReadFile(_) => Authorization::Allow,
            ToolCall::FileEdit(_) => match mode {
                SessionMode::FullAccess => Authorization::Allow,
                SessionMode::Confirm => Authorization::Confirm,
            },
            ToolCall::Todo(_)
            | ToolCall::GenUiPage(_)
            | ToolCall::Wait(_)
            | ToolCall::RunSubagent(_)
            | ToolCall::ManageSubagent(_)
            | ToolCall::A2a(_) => Authorization::Allow,
        }
    }

    fn authorize_command(&self, mode: SessionMode, command: &str) -> Authorization {
        match mode {
            SessionMode::FullAccess => Authorization::Allow,
            SessionMode::Confirm => {
                if is_builtin_read_only_command(command) {
                    Authorization::Allow
                } else {
                    Authorization::Confirm
                }
            }
        }
    }
}

fn is_builtin_read_only_command(command: &str) -> bool {
    let command = command.trim();
    if command.is_empty() || contains_shell_control_syntax(command) {
        return false;
    }
    let Some(program) = first_word(command) else {
        return false;
    };
    // Do not trust a different executable merely because its basename matches.
    let program = program.to_ascii_lowercase();

    matches!(
        program.as_str(),
        "pwd"
            | "ls"
            | "dir"
            | "cat"
            | "head"
            | "tail"
            | "rg"
            | "cd"
            | "get-location"
            | "get-childitem"
            | "get-child-item"
            | "get-content"
            | "select-string"
    ) && !contains_dangerous_read_flag(command)
}

fn contains_shell_control_syntax(command: &str) -> bool {
    // This is deliberately a small literal subset, not a shell parser. Quotes
    // do not make substitutions safe, and backslash escaping differs between
    // PowerShell and POSIX shells. Anything richer requires confirmation.
    command.chars().any(|c| {
        !c.is_alphanumeric()
            && !matches!(
                c,
                ' ' | '\t'
                    | '_'
                    | '-'
                    | '.'
                    | '/'
                    | '\\'
                    | ':'
                    | ','
                    | '='
                    | '['
                    | ']'
                    | '*'
                    | '?'
                    | '@'
                    | '%'
                    | '+'
                    | '~'
                    | '\''
                    | '"'
            )
    })
}

fn contains_dangerous_read_flag(command: &str) -> bool {
    let lower = command.to_ascii_lowercase();
    ["--exec", "--pre", "--pre-glob", "-replace", "-raw |"]
        .iter()
        .any(|flag| lower.contains(flag))
}

fn first_word(command: &str) -> Option<&str> {
    command.split_whitespace().next()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::call::RunTaskArgs;

    fn run(command: &str) -> ToolCall {
        ToolCall::RunTask(RunTaskArgs {
            command: command.to_string(),
            description: "test".to_string(),
            wait_ms: 0,
            timeout_ms: None,
            detach: false,
        })
    }

    #[test]
    fn manage_task_allows_list_check_and_kill_but_checks_input() {
        let engine = ToolPolicyEngine::default();
        let id = crate::TerminalId::parse("task-1").unwrap();
        assert_eq!(
            engine.authorize(
                SessionMode::Confirm,
                &ToolCall::ManageTask(ManageTaskArgs::List)
            ),
            Authorization::Allow
        );
        assert_eq!(
            engine.authorize(
                SessionMode::Confirm,
                &ToolCall::ManageTask(ManageTaskArgs::Check {
                    task_id: id.clone()
                })
            ),
            Authorization::Allow
        );
        assert_eq!(
            engine.authorize(
                SessionMode::Confirm,
                &ToolCall::ManageTask(ManageTaskArgs::Kill {
                    task_id: id.clone()
                })
            ),
            Authorization::Allow
        );
        assert_eq!(
            engine.authorize(
                SessionMode::Confirm,
                &ToolCall::ManageTask(ManageTaskArgs::Input {
                    task_id: id.clone(),
                    input: "ls -Force".to_string(),
                    wait_ms: 0,
                })
            ),
            Authorization::Allow
        );
        assert_eq!(
            engine.authorize(
                SessionMode::Confirm,
                &ToolCall::ManageTask(ManageTaskArgs::Input {
                    task_id: id,
                    input: "y".to_string(),
                    wait_ms: 0,
                })
            ),
            Authorization::Confirm
        );
    }

    #[test]
    fn confirm_allows_literal_reads_but_requires_approval_for_shell_syntax() {
        let engine = ToolPolicyEngine::default();
        for command in [
            "rg foo src",
            "Get-Content Cargo.toml",
            "ls -Force",
            "cd crates",
        ] {
            assert_eq!(
                engine.authorize(SessionMode::Confirm, &run(command)),
                Authorization::Allow
            );
        }
        for command in [
            "cat a | sh",
            "rg foo > out",
            "ls; rm a",
            "echo $(whoami)",
            r#"Get-Content "$(Write-Output probe)""#,
            r#"ls "$(printf probe)""#,
            r#"ls "`id`""#,
            r"Get-ChildItem .\; Write-Output probe",
            "/tmp/rg --files",
            r"C:\untrusted\rg --files",
            "rg --pre=helper needle .",
        ] {
            assert_eq!(
                engine.authorize(SessionMode::Confirm, &run(command)),
                Authorization::Confirm,
                "{command}"
            );
        }
    }

    #[test]
    fn removed_policy_cannot_be_selected_or_deserialized() {
        assert!(SessionMode::parse("watch").is_err());
        assert!(serde_json::from_str::<SessionMode>("\"watch\"").is_err());
        assert_eq!(
            serde_json::to_string(&SessionMode::Confirm).unwrap(),
            "\"confirm\""
        );
    }
}
