//! Provider-configured streaming model transport for turns and internal requests.

mod base;
pub mod catalog_store;
mod client;
mod config;
mod credential_env;
mod discover;
mod error;
mod message;
pub mod provider_catalog;
mod retry;
mod types;

pub use base::BaseClient;
pub use catalog_store::{
    BUNDLED_MODEL_CATALOG_REL_PATH, BuiltCatalog, CatalogFamilySummary, CatalogFetchOutcome,
    CatalogMetadata, CatalogModelEntry, CatalogModelIndexEntry, DEFAULT_MODELS_DEV_URL,
    FIRST_PARTY_VENDORS, MODEL_CATALOG_REL_PATH, MODEL_CATALOG_SCHEMA_VERSION,
    MODEL_EXTRA_REL_PATH, fetch_models_dev_catalog, list_catalog_model_index_streaming,
    load_catalog_family_streaming, locate_bundled_catalog_path, lookup_profiles_streaming,
    model_catalog_status, normalize_first_party_vendor, parse_catalog_file,
    parse_models_dev_json_reader, read_catalog_metadata, resolve_catalog_path,
    seed_bundled_catalog_preserving_profiles, should_seed_catalog, stream_catalog_entries,
    summarize_catalog_families_streaming, write_catalog_yaml,
};
pub use client::ConfiguredModelClient;
pub use config::{
    AgentModelConfig, AgentModelEntry, AgentProviderConfig, ContextConfig, DefaultModelConfig,
    ModelCapabilities, ModelCatalog, ModelClientConfig, ModelConfig, ModelFamilySpec, ModelSpec,
    ProviderConfig, ReasoningEffort, ReasoningSpec, ReasoningSummary, RequestPolicy,
    SubagentModelConfig, configured_model_ids_for_provider, read_extra_model_families,
    serialize_extra_model_families,
};
pub use credential_env::is_api_key_env_set;
pub use discover::{
    DEFAULT_FALLBACK_CONTEXT_WINDOW_TOKENS, DEFAULT_FALLBACK_MAX_OUTPUT_TOKENS,
    DiscoverModelsResult, DiscoveredModel, ModelMatchKind, ModelMatchSource, UpstreamModelMetadata,
    discover_models_from_payload, discover_models_from_payload_with_catalog,
    discover_models_with_catalog, match_provider_preset_by_url,
};
pub use error::{ModelClientError, parse_input_item_limit};
pub use provider_catalog::{
    BUNDLED_PROVIDER_CATALOG_REL_PATH, PROVIDER_CATALOG_REL_PATH, PROVIDER_CATALOG_SCHEMA_VERSION,
    PROVIDER_EXTRA_REL_PATH, ProviderCatalogFile, ProviderCatalogMetadata,
    locate_bundled_provider_catalog_path, probe_env_providers_from_catalog, read_extra_providers,
    read_provider_catalog, read_provider_catalog_at, read_provider_catalog_metadata,
    resolve_provider_catalog_path, serialize_extra_providers, should_seed_provider_catalog,
};
pub use retry::{
    MAX_MODEL_RETRIES, RetryInfo, error_kind, request_with_max_attempts, request_with_retry,
    retry_info, retry_info_with_limit, wait_before_retry,
};
pub use types::{
    FinishReason, ModelClient, ModelLimits, ModelNotice, ModelReply, ModelSelection,
    ModelStreamEvent, ModelUsage, StreamToolCall,
};

pub use message::{input_item_count, responses_input_entry_size};

pub(crate) fn ensure_tls_provider() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}
