//! Standalone multi-session agent daemon core for the dwoagent rewrite.

pub mod a2a;
#[cfg(test)]
mod a2a_tests;
mod collab;
#[cfg(test)]
mod collab_tests;
mod compaction;
mod error;
mod events;
mod hooks;
mod model_request;
mod permission;
mod persistent;
mod profile;
mod progress;
pub mod project;
mod prompt;
mod service;
mod session;
mod session_record;
mod session_search;
pub mod session_status;
mod storage;
#[cfg(test)]
mod test_support;
mod tool_calls;
mod tool_exec;
mod turn;
mod usage_tracker;

pub use dwo_context::{
    CompactionState, ContentAnnotations, ContentAudienceRole, ContentBlock, ContextManager,
    ContextMessage, EmbeddedResourceContents, EnvChange, LastRequestUsage, MessageContent,
    MessageKind, MessageRole, SessionContext, SessionUsage, SystemPromptBlock, SystemPromptBuilder,
    TurnId,
};
pub use dwo_model_client::{
    AgentModelConfig, AgentModelEntry, AgentProviderConfig, BUNDLED_MODEL_CATALOG_REL_PATH,
    BUNDLED_PROVIDER_CATALOG_REL_PATH, BuiltCatalog, CatalogFamilySummary, CatalogFetchOutcome,
    CatalogMetadata, CatalogModelEntry, CatalogModelIndexEntry, ConfiguredModelClient,
    ContextConfig, DEFAULT_FALLBACK_CONTEXT_WINDOW_TOKENS, DEFAULT_FALLBACK_MAX_OUTPUT_TOKENS,
    DEFAULT_MODELS_DEV_URL, DefaultModelConfig, DiscoverModelsResult, DiscoveredModel,
    FIRST_PARTY_VENDORS, FinishReason, MODEL_CATALOG_REL_PATH, MODEL_CATALOG_SCHEMA_VERSION,
    MODEL_EXTRA_REL_PATH, ModelCapabilities, ModelCatalog, ModelClient, ModelClientConfig,
    ModelClientError, ModelConfig, ModelFamilySpec, ModelLimits, ModelMatchKind, ModelMatchSource,
    ModelNotice, ModelReply, ModelSelection, ModelSpec, ModelStreamEvent, ModelUsage,
    PROVIDER_CATALOG_REL_PATH, PROVIDER_CATALOG_SCHEMA_VERSION, PROVIDER_EXTRA_REL_PATH,
    ProviderCatalogFile, ProviderCatalogMetadata, ProviderConfig, ReasoningEffort, ReasoningSpec,
    ReasoningSummary, RequestPolicy, StreamToolCall, SubagentModelConfig, UpstreamModelMetadata,
    configured_model_ids_for_provider, discover_models_from_payload,
    discover_models_from_payload_with_catalog, discover_models_with_catalog,
    fetch_models_dev_catalog, is_api_key_env_set, list_catalog_model_index_streaming,
    load_catalog_family_streaming, locate_bundled_catalog_path,
    locate_bundled_provider_catalog_path, lookup_profiles_streaming, match_provider_preset_by_url,
    model_catalog_status, normalize_first_party_vendor, parse_catalog_file,
    parse_models_dev_json_reader, probe_env_providers_from_catalog, read_catalog_metadata,
    read_extra_model_families, read_extra_providers, read_provider_catalog,
    read_provider_catalog_at, read_provider_catalog_metadata, resolve_catalog_path,
    resolve_provider_catalog_path, seed_bundled_catalog_preserving_profiles,
    serialize_extra_model_families, serialize_extra_providers, should_seed_catalog,
    should_seed_provider_catalog, stream_catalog_entries, summarize_catalog_families_streaming,
    write_catalog_yaml,
};
pub use dwo_tools::{ConfirmationDecision, ConfirmationRequest, SessionMode};
pub use error::SessionServiceError;
pub use events::{
    ActiveStepSnapshot, ActiveToolCall, ClientTranscriptEvent, CompactionTrigger,
    DEFAULT_SPINE_PAGE_TURNS, FileChange, NotificationLevel, PendingApprovalSummary,
    PendingPermission, RuntimePhase, SPINE_PROSE_MAX_CHARS, SessionCompaction, SessionEvent,
    SessionEventNotice, SessionEventPayload, SessionNotification, SessionRelay, SessionRelayKind,
    SessionRuntimeSummary, SessionSnapshot, SessionSpinePage, SessionStatusSnapshot,
    SessionTurnSummary, SessionUsageSnapshot, SessionView, SessionWatch, TerminalTurnStatus,
    UserMessageSource, classify_turn_error,
};
pub use profile::{
    AGENTS_DIR, AGENTS_RULES_FILE, AgentProfileConfig, CLIENT_PREFS_FILE, CONFIG_DIR, DATABASE_DIR,
    HOOKS_FILE, HOOKS_STATE_FILE, LEGACY_ONBOARDING_FILE, LoadedAgentProfile, LogLevel,
    LoggingConfig, MODEL_CATALOG_FILE, MODEL_EXTRA_FILE, MODELS_DIR, PROVIDER_CATALOG_FILE,
    PROVIDER_EXTRA_FILE, PROVIDERS_DIR, PublicWebsocketConfig, SKILLS_DIR, STATE_DB_FILE,
    SYSTEM_PROMPT_FILE, WebsocketConfig, WebsocketMode, load_profile,
};
pub use progress::{SessionProgress, SessionProgressWatch};
pub use project::{
    AGENTS_FILE, CreateProject, Project, ProjectError, ProjectService, Section, SessionAssignment,
};
pub use service::{
    BtwQuestion, EditPrompt, NewSession, PreparedProfile, SessionDeletionHook, SessionListItem,
    SessionListPage, SessionListQuery, SessionService, SessionViewOptions, WorkspaceResolver,
};
pub use session::{
    CompactionAccepted, EndpointId, MessageId, PromptAccepted, QuestionnaireReceipt,
    QuestionnaireReply, SessionHandle,
};
pub use session_record::{
    ExecutionPlan, PendingQuestionnaire, QuestionnaireId, SessionConfig, SessionConfigUpdate,
    SessionHeader, SessionId, SessionInfo, SessionLlmSettings, SessionRecord, SessionUpdate,
    SessionWorkspace,
};
pub use session_search::{SessionSearchQuery, SessionSearchResult, SessionSearchTurnHit};
pub use storage::genui::{GenUiCommand, GenUiList, GenUiResult};
pub use storage::openui::{OpenUiPage, OpenUiPatch, OpenUiUpdate};
pub use storage::{
    DatabaseStorageStats, DatabaseVacuumResult, IndexedTurn, MessageLocation, ModelUsageDailyRow,
    ModelUsageDelta, RepositoryView, SessionStorageStat, SqliteSessionRepository,
    UserPromptLocation, reclaim_os_heaps,
};
