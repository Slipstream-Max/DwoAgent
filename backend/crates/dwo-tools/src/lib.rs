//! Tool execution primitives shared by every dwoagent ingress.

pub mod a2a_tool;
pub mod call;
mod exec;
pub mod file_edit;
pub mod genui;
pub mod images;
pub mod manager;
pub mod policy;
pub mod prompt;
pub mod questionnaire;
mod read_file;
pub mod result;
pub mod schema;
pub mod subagent;
mod telemetry;
pub mod terminal;
mod text_encoding;
pub mod todo;
pub mod wait;

pub use a2a_tool::{A2aHandler, A2aRequest, A2aToolResponse};
pub use call::{ParsedToolCall, ToolCall, ToolCallParseError};
pub use file_edit::{FileEditManager, count_patch_lines};
pub use manager::{
    ConfirmationDecision, ConfirmationHandler, ConfirmationRequest, ExecutionContext, ToolManager,
    ToolProfile,
};
pub use policy::{Authorization, SessionMode, ToolPolicyEngine};
pub use questionnaire::QuestionnaireQuestion;
pub use result::ToolResult;
pub use subagent::{
    ManageSubagentRequest, RunSubagentRequest, RunSubagentSpec, SubagentAction, SubagentHandler,
    SubagentToolResponse,
};
pub use telemetry::{ToolEvent, ToolEventHandler};
pub use terminal::{TerminalId, TerminalManager, TerminalSnapshot};
pub use todo::{
    TodoAction, TodoEntry, TodoEntryPriority, TodoEntryStatus, TodoHandler, TodoRequest,
    TodoResponse,
};
pub use wait::{WaitHandler, WaitMode, WaitRequest, WaitToolResponse};
