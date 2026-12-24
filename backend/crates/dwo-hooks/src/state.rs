use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};

use crate::schema::{HookScope, HookTrustStatus, normalize_file_key};

/// Persistent sidecar state stored in `<profile>/config/hooks-state.json`.
/// Keeping toggle and workspace trust state outside `hooks.json` preserves
/// 100% schema compatibility with Claude Code and Codex.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct HooksState {
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub disabled: BTreeSet<String>,
    /// Map of normalized workspace `hooks.json` path -> trusted `sha256:...` digest.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub trusted_files: BTreeMap<String, String>,
}

impl HooksState {
    pub fn load(profile_root: &Path) -> Self {
        let path = Self::state_path(profile_root);
        match std::fs::read(&path) {
            Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_default(),
            Err(_) => Self::default(),
        }
    }

    pub fn save_sync(&self, profile_root: &Path) -> Result<()> {
        let path = Self::state_path(profile_root);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let bytes = serde_json::to_vec_pretty(self)?;
        dwo_platform::atomic_file::write_sync(&path, &bytes)
            .with_context(|| format!("write {}", path.display()))
    }

    pub async fn save(&self, profile_root: &Path) -> Result<()> {
        let path = Self::state_path(profile_root);
        if let Some(parent) = path.parent() {
            tokio::fs::create_dir_all(parent).await?;
        }
        let bytes = serde_json::to_vec_pretty(self)?;
        dwo_platform::atomic_file::write_private(&path, bytes)
            .await
            .with_context(|| format!("write {}", path.display()))
    }

    pub fn state_path(profile_root: &Path) -> PathBuf {
        profile_root.join(dwo_paths::HOOKS_STATE_FILE)
    }

    pub fn is_enabled(&self, hook_id: &str) -> bool {
        !self.disabled.contains(hook_id)
    }

    pub fn set_enabled(&mut self, hook_id: &str, enabled: bool) -> bool {
        if enabled {
            self.disabled.remove(hook_id)
        } else {
            self.disabled.insert(hook_id.to_string())
        }
    }

    pub fn trust_status(
        &self,
        scope: HookScope,
        file_path: &Path,
        current_hash: Option<&str>,
    ) -> HookTrustStatus {
        if scope == HookScope::Global {
            return HookTrustStatus::Trusted;
        }
        let key = normalize_file_key(file_path);
        match (self.trusted_files.get(&key), current_hash) {
            (Some(saved), Some(current)) if saved == current => HookTrustStatus::Trusted,
            (Some(_), _) => HookTrustStatus::Modified,
            (None, _) => HookTrustStatus::Untrusted,
        }
    }

    pub fn set_trusted(&mut self, file_path: &Path, content_hash: Option<String>) {
        let key = normalize_file_key(file_path);
        match content_hash {
            Some(hash) => {
                self.trusted_files.insert(key, hash);
            }
            None => {
                self.trusted_files.remove(&key);
            }
        }
    }
}
