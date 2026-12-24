//! Model context, prompt construction, environment updates, and compaction.

pub mod compaction;
pub mod env_watcher;
mod history;
mod manager;
mod message;
pub mod prompt;
pub mod prompt_directives;
pub mod shell;
mod token;

pub use compaction::{
    COMPACT_CHUNK_INSTRUCTION, COMPACT_INSTRUCTION, COMPACT_MERGE_INSTRUCTION, CompactionPlan,
    CompactionPlanner, CompactionStats, CompactionView, DEFAULT_ITEM_MARGIN,
    DEFAULT_MIN_TAIL_ITEMS, DEFAULT_RECENT_CONTEXT_BYTES, DEFAULT_RECENT_USER_BYTES, ItemBudget,
    PlannedCompaction, render_messages_for_chunked_summary, slim_summary_messages,
    split_utf8_chunks,
};
pub use env_watcher::{ActiveSibling, DynamicEnvironmentSnapshot, EnvChange, EnvWatcherState};
pub use history::{ContextMessages, MessageDescriptor, MessageEntry, MessageStore};
pub use manager::{
    CompactionState, ContextManager, LastRequestUsage, PendingContextMessage, PendingMessageBatch,
    PersistentTiming, SessionContext, SessionUsage,
};
pub use message::{
    ContentAnnotations, ContentAudienceRole, ContentBlock, ContextMessage,
    EmbeddedResourceContents, MessageContent, MessageKind, MessageRole, ToolResultRecord, TurnId,
};
pub use prompt::{
    AgentProfilePaths, EnvironmentSnapshot, PromptBuildError, PromptSnapshot, RuleSnapshot,
    SkillSnapshot, SystemPromptBlock, SystemPromptBuilder, external_skill_id, managed_skill_id,
    normalize_skill_id, scan_skill_source,
};
pub use prompt_directives::{
    AvailableSession, AvailableSkill, DirectiveKinds, directive_kinds,
    expand as expand_prompt_directives, routes_to_channel_command, session_directive_ids,
};
pub use shell::Shell;
pub use token::{
    estimate_content_tokens, estimate_context_tokens, estimate_message_tokens,
    estimate_text_tokens, estimate_tool_tokens,
};
