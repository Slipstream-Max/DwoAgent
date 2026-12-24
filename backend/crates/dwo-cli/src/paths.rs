use std::path::{Path, PathBuf};

use anyhow::Result;

/// Resolve the profile directory: explicit `--path`, then `DWO_PROFILE`, then
/// the per-user platform default. Values are profile directories, never
/// `profile.yaml` file paths.
pub(super) fn resolve_profile_root(explicit: Option<PathBuf>) -> Result<PathBuf> {
    if let Some(path) = explicit {
        return Ok(path);
    }
    if let Some(path) = std::env::var_os("DWO_PROFILE").filter(|value| !value.is_empty()) {
        return Ok(PathBuf::from(path));
    }
    Ok(dwo_paths::default_profile_root()?)
}

pub(super) fn config_path(profile_root: &Path) -> PathBuf {
    profile_root.join("profile.yaml")
}
