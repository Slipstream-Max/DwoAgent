use std::sync::{Arc, OnceLock};

use serde_json::{Value, json};

use crate::call::{
    DEFAULT_READ_FILE_LINES, DEFAULT_WAIT_SEC, MAX_READ_FILE_BATCH, MAX_READ_FILE_LINES,
    MAX_REST_SEC, MAX_RUN_SUBAGENT_BATCH, MAX_TASK_SUMMARY_CHARS, MAX_WAIT_SEC,
};
use crate::manager::ToolProfile;

pub fn tool_schemas() -> Vec<Value> {
    tool_schemas_for(ToolProfile::Root)
}

pub fn shared_tool_schemas_for(profile: ToolProfile) -> Arc<[Value]> {
    static ROOT: OnceLock<Arc<[Value]>> = OnceLock::new();
    static SUB_RW: OnceLock<Arc<[Value]>> = OnceLock::new();
    static SUB_RO: OnceLock<Arc<[Value]>> = OnceLock::new();
    let slot = match profile {
        ToolProfile::Root => &ROOT,
        ToolProfile::Subagent { readonly: false } => &SUB_RW,
        ToolProfile::Subagent { readonly: true } => &SUB_RO,
    };
    Arc::clone(slot.get_or_init(|| Arc::from(tool_schemas_for(profile))))
}

pub fn tool_schemas_for(profile: ToolProfile) -> Vec<Value> {
    match profile {
        ToolProfile::Root => vec![
            run_task_schema(),
            manage_task_schema(),
            read_file_schema(),
            file_edit_schema(),
            rest_schema(false),
            todo_schema(),
            crate::genui::schema(),
            run_subagent_schema(),
            manage_subagent_schema(),
            a2a_schema(),
        ],
        ToolProfile::Subagent { readonly } => {
            let mut schemas = vec![run_task_schema(), manage_task_schema(), read_file_schema()];
            if !readonly {
                schemas.push(file_edit_schema());
            }
            schemas.push(rest_schema(true));
            schemas
        }
    }
}

pub fn todo_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "todo",
            "description": "Read or replace the current session todo list. This tool never starts another turn.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type":"string", "enum":["get", "update"]},
                    "entries": {
                        "type":"array",
                        "items": {
                            "type":"object",
                            "properties": {
                                "content":{"type":"string", "maxLength":100},
                                "priority":{"type":"string", "enum":["high", "medium", "low"]},
                                "status":{"type":"string", "enum":["pending", "in_progress", "completed", "cancelled"]}
                            },
                            "required":["content", "priority", "status"],
                            "additionalProperties":false
                        }
                    }
                },
                "required":["action", "entries"],
                "additionalProperties":false
            }
        }
    })
}

pub fn read_file_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "read_file",
            "description": "Read one or more UTF-8 text files or add PNG, JPEG, GIF, or WebP images to model context in a single call. Each entry in files specifies a path and optional text paging (cursor, line_count, offset). Images are downscaled to about 1300x1300 pixels and re-encoded as lossless WebP before entering model context. Text output per file is contiguous and capped at 20000 UTF-8 bytes, with an 80000 UTF-8 byte combined text cap per call. Start at a 1-based line with cursor and an optional 0-based Unicode character offset. If more text remains, pass the returned next_cursor and next_offset unchanged to continue.",
            "parameters": {
                "type": "object",
                "properties": {
                    "files": {
                        "type": "array",
                        "minItems": 1,
                        "maxItems": MAX_READ_FILE_BATCH,
                        "description": "One or more files to read in order.",
                        "items": {
                            "type": "object",
                            "properties": {
                                "path": {
                                    "type": "string",
                                    "description": "File path. Relative paths are resolved from the session working directory."
                                },
                                "cursor": {
                                    "type": "integer",
                                    "minimum": 1,
                                    "default": 1,
                                    "description": "Optional 1-based start line. Defaults to 1. For continuation, use the returned next_cursor."
                                },
                                "line_count": {
                                    "type": "integer",
                                    "minimum": 1,
                                    "maximum": MAX_READ_FILE_LINES,
                                    "default": DEFAULT_READ_FILE_LINES,
                                    "description": "Optional number of text lines to return. Defaults to 500 and cannot exceed 500."
                                },
                                "offset": {
                                    "type": "integer",
                                    "minimum": 0,
                                    "default": 0,
                                    "description": "Optional 0-based Unicode character offset within cursor. Defaults to 0. For continuation, use the returned next_offset."
                                }
                            },
                            "required": ["path"],
                            "additionalProperties": false
                        }
                    }
                },
                "required": ["files"],
                "additionalProperties": false
            }
        }
    })
}

pub fn run_task_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "run_task",
            "description": "Start a command in a fresh interactive shell in the session workspace. Waits up to wait_sec seconds for exit (returns immediately if a user follow-up arrives); if still running, returns current output and task_id while continuing in the background. cwd is not a parameter.",
            "parameters": {
                "type": "object",
                "properties": {
                    "command": {
                        "type": "string",
                        "description": "Command to execute in the session workspace."
                    },
                    "description": {
                        "type": "string",
                        "maxLength": MAX_TASK_SUMMARY_CHARS,
                        "description": "Short description of the task shown in manage_task listings and UI."
                    },
                    "wait_sec": {
                        "type": "integer",
                        "minimum": 0,
                        "maximum": MAX_WAIT_SEC,
                        "default": DEFAULT_WAIT_SEC,
                        "description": "Maximum seconds to wait for exit in this call; reaching it does not stop the task. 0 returns immediately and lifts the 10-minute runtime cap, which is what long-running jobs need."
                    },
                    "detach": {
                        "type": "boolean",
                        "default": false,
                        "description": "Start a process that must outlive this session, such as a server another step will connect to. The command runs in its own session without a PTY, ignores wait/timeout, survives client shutdown, and is only stopped by manage_task action=kill."
                    }
                },
                "required": ["command", "description"],
                "additionalProperties": false
            }
        }
    })
}

pub fn manage_task_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "manage_task",
            "description": "Manage tasks started by run_task: list active and recent tasks, check status and unread output without blocking, send a line of stdin input (Enter is appended automatically), or kill a task.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": ["list", "check", "input", "kill"],
                        "description": "Operation to perform."
                    },
                    "task_id": {
                        "type": "string",
                        "description": "Target task ID returned by run_task. Required for check, input, and kill; omit for list."
                    },
                    "input": {
                        "type": "string",
                        "description": "Plain line or command to write to the running task's stdin when action is 'input'. Enter is appended automatically if absent; empty string presses Enter."
                    },
                    "wait_sec": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": MAX_WAIT_SEC,
                        "default": DEFAULT_WAIT_SEC,
                        "description": "Maximum seconds to wait for output or exit when action is 'input'. Defaults to 60. Ignored for list, check, and kill."
                    }
                },
                "required": ["action"],
                "additionalProperties": false
            }
        }
    })
}

pub fn file_edit_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "file_edit",
            "description": "Apply a structured patch to add, replace, update, move, or delete files.",
            "parameters": {
                "type":"object",
                "properties":{"patch":{"type":"string"}},
                "required":["patch"],
                "additionalProperties":false
            }
        }
    })
}

pub fn rest_schema(subagent: bool) -> Value {
    let mut properties = serde_json::Map::new();
    properties.insert(
        "seconds".to_string(),
        json!({
            "type": "integer",
            "minimum": 1,
            "maximum": MAX_REST_SEC,
            "default": DEFAULT_WAIT_SEC,
            "description": "Maximum seconds to rest (1..=43200, default 60). Returns early on new input and reports the current time."
        }),
    );
    properties.insert(
        "tasks".to_string(),
        json!({
            "type": "array",
            "items": {"type": "string"},
            "description": "Optional background task_id values to wait for."
        }),
    );
    if !subagent {
        properties.insert(
            "agents".to_string(),
            json!({
                "type": "array",
                "items": {"type": "string"},
                "description": "Optional child subagent session IDs to wait for."
            }),
        );
        properties.insert(
            "rounds".to_string(),
            json!({
                "type": "array",
                "items": {"type": "string"},
                "description": "Optional outbound A2A round_id values to wait for."
            }),
        );
    }
    properties.insert(
        "mode".to_string(),
        json!({
            "type": "string",
            "enum": ["any", "all"],
            "default": "any",
            "description": "Return when any listed target settles ('any') or wait until every listed target finishes ('all')."
        }),
    );
    json!({
        "type": "function",
        "function": {
            "name": "rest",
            "description": if subagent {
                "Pause the current turn for a timer or until listed background tasks settle. Interrupted immediately by user messages or unlisted background task exits."
            } else {
                "Pause the current turn for a timer or until listed background tasks, subagents, or A2A rounds settle. Interrupted immediately by user messages or unexpected background/A2A events."
            },
            "parameters": {
                "type": "object",
                "properties": Value::Object(properties),
                "additionalProperties": false
            }
        }
    })
}

pub fn run_subagent_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "run_subagent",
            "description": "Spawn one or more child subagent sessions in parallel in the current workspace to run independent subtasks and return their final answers. Each entry in agents defines one child session (prompt required; optional title, readonly, fork, model, reasoning). Waits up to wait_sec seconds (0 starts all in background immediately) according to wait_mode ('all' waits until every subagent settles, 'any' returns as soon as any settles); any subagents still running return their agent_id with status='running' and continue in the background.",
            "parameters": {
                "type": "object",
                "properties": {
                    "agents": {
                        "type": "array",
                        "minItems": 1,
                        "maxItems": MAX_RUN_SUBAGENT_BATCH,
                        "description": "One or more child subagents to spawn in parallel.",
                        "items": {
                            "type": "object",
                            "properties": {
                                "prompt": {
                                    "type": "string",
                                    "description": "Clear, self-contained instructions for the subagent."
                                },
                                "title": {
                                    "type": "string",
                                    "description": "Optional short title for the child session."
                                },
                                "readonly": {
                                    "type": "boolean",
                                    "default": false,
                                    "description": "When true, disables file_edit and auto-denies shell commands that require confirmation."
                                },
                                "fork": {
                                    "type": "boolean",
                                    "default": false,
                                    "description": "When true, forks committed parent conversation context into the child session."
                                },
                                "model": {
                                    "type": "string",
                                    "description": "Optional model override for the child session."
                                },
                                "reasoning": {
                                    "type": "string",
                                    "description": "Optional reasoning override for the child session."
                                }
                            },
                            "required": ["prompt"],
                            "additionalProperties": false
                        }
                    },
                    "wait_sec": {
                        "type": "integer",
                        "minimum": 0,
                        "maximum": MAX_WAIT_SEC,
                        "default": DEFAULT_WAIT_SEC,
                        "description": "Maximum seconds to wait for spawned subagents to complete (0..=600, default 60; 0 starts in background immediately)."
                    },
                    "wait_mode": {
                        "type": "string",
                        "enum": ["all", "any"],
                        "default": "all",
                        "description": "When spawning multiple subagents with wait_sec > 0, wait until every subagent finishes ('all', default) or return as soon as any subagent finishes ('any')."
                    }
                },
                "required": ["agents"],
                "additionalProperties": false
            }
        }
    })
}

pub fn manage_subagent_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "manage_subagent",
            "description": "Manage child subagents created by this session: list children, check status and latest answer without blocking, send follow-up input, or close a child session.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": ["list", "check", "input", "close"],
                        "description": "Operation to perform."
                    },
                    "agent_id": {
                        "type": "string",
                        "description": "Target child session ID returned by run_subagent. Required for check, input, and close; omit for list."
                    },
                    "message": {
                        "type": "string",
                        "description": "Follow-up prompt for action='input'."
                    },
                    "wait_sec": {
                        "type": "integer",
                        "minimum": 0,
                        "maximum": MAX_WAIT_SEC,
                        "default": DEFAULT_WAIT_SEC,
                        "description": "Maximum seconds to wait for completion when action='input' (0..=600, default 60)."
                    }
                },
                "required": ["action"],
                "additionalProperties": false
            }
        }
    })
}

pub fn a2a_schema() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "a2a",
            "description": "Communicate with peer root sessions: list unsettled inbound/outbound messages, or send a message to another session (automatically settles any open inbound request from that session).",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": ["list", "send"],
                        "description": "Operation to perform."
                    },
                    "to": {
                        "type": "string",
                        "description": "Target peer session ID for action='send'."
                    },
                    "message": {
                        "type": "string",
                        "description": "Message text for action='send'."
                    }
                },
                "required": ["action"],
                "additionalProperties": false
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn read_file_schema_describes_line_and_offset_paging() {
        let schema = read_file_schema();
        let parameters = &schema["function"]["parameters"];
        assert_eq!(parameters["required"], json!(["files"]));
        assert_eq!(parameters["additionalProperties"], false);
        let files = &parameters["properties"]["files"];
        assert_eq!(files["type"], "array");
        assert_eq!(files["minItems"], 1);
        assert_eq!(files["maxItems"], MAX_READ_FILE_BATCH);
        let item = &files["items"];
        assert_eq!(item["required"], json!(["path"]));
        assert_eq!(item["additionalProperties"], false);
        assert!(item["properties"].get("path").is_some());
        assert!(item["properties"].get("cursor").is_some());
        assert_eq!(item["properties"]["cursor"]["default"], 1);
        assert_eq!(item["properties"]["line_count"]["minimum"], 1);
        assert_eq!(item["properties"]["line_count"]["maximum"], 500);
        assert_eq!(item["properties"]["line_count"]["default"], 500);
        assert_eq!(item["properties"]["offset"]["minimum"], 0);
        assert_eq!(item["properties"]["offset"]["default"], 0);
    }

    #[test]
    fn todo_schema_requires_action_and_entries() {
        let parameters = &todo_schema()["function"]["parameters"];
        assert_eq!(parameters["required"], json!(["action", "entries"]));
        assert_eq!(
            parameters["properties"]["entries"]["items"]["additionalProperties"],
            false
        );
    }

    #[test]
    fn run_task_and_manage_task_schemas_have_explicit_contracts() {
        let run_params = &run_task_schema()["function"]["parameters"];
        assert!(run_params["properties"].get("cwd").is_none());
        assert_eq!(run_params["required"], json!(["command", "description"]));
        assert!(run_params["properties"].get("summary").is_none());
        assert!(run_params["properties"].get("description").is_some());
        assert_eq!(run_params["properties"]["wait_sec"]["default"], 60);
        assert_eq!(run_params["properties"]["wait_sec"]["maximum"], 600);
        assert_eq!(run_params["properties"]["wait_sec"]["minimum"], 0);
        assert_eq!(run_params["properties"]["detach"]["default"], false);
        assert!(run_params["properties"].get("long_task").is_none());
        assert!(run_params["properties"].get("cmd").is_none());
        assert!(run_params["properties"].get("command").is_some());
        assert_eq!(run_params["additionalProperties"], false);

        let manage_params = &manage_task_schema()["function"]["parameters"];
        assert_eq!(manage_params["required"], json!(["action"]));
        assert_eq!(
            manage_params["properties"]["action"]["enum"],
            json!(["list", "check", "input", "kill"])
        );
        assert_eq!(manage_params["properties"]["wait_sec"]["default"], 60);
        assert_eq!(manage_params["additionalProperties"], false);

        let a2a_params = &a2a_schema()["function"]["parameters"];
        assert_eq!(a2a_params["required"], json!(["action"]));
        assert_eq!(
            a2a_params["properties"]["action"]["enum"],
            json!(["list", "send"])
        );
        assert!(a2a_params["properties"].get("round_id").is_none());
        assert_eq!(a2a_params["additionalProperties"], false);

        let sub_params = &run_subagent_schema()["function"]["parameters"];
        assert_eq!(sub_params["required"], json!(["agents"]));
        assert_eq!(sub_params["additionalProperties"], false);
        assert_eq!(sub_params["properties"]["agents"]["minItems"], 1);
        assert_eq!(
            sub_params["properties"]["agents"]["maxItems"],
            MAX_RUN_SUBAGENT_BATCH
        );
        assert_eq!(
            sub_params["properties"]["agents"]["items"]["required"],
            json!(["prompt"])
        );
        assert_eq!(
            sub_params["properties"]["agents"]["items"]["additionalProperties"],
            false
        );
        assert_eq!(sub_params["properties"]["wait_sec"]["default"], 60);
        assert_eq!(sub_params["properties"]["wait_mode"]["default"], "all");
        assert_eq!(
            sub_params["properties"]["wait_mode"]["enum"],
            json!(["all", "any"])
        );
    }
}
