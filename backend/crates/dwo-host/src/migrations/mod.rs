//! Versioned, one-shot legacy migrations isolated from the normal daemon startup path.
//!
//! A version sentinel at `database/.schema_version` gates execution so an already
//! up-to-date profile checks once in O(1) and skips every historical migration.

pub mod v1_profile_layout;
pub mod v2_sqlite_layout;
pub mod v3_schedule_schema;
pub mod v4_pairing_backfill;
pub mod v5_agents_layout;
pub mod v6_catalog_and_providers;
pub mod v7_deepseek_v4_pro_tools;

use std::path::{Path, PathBuf};

use anyhow::{Context, Result};

/// Latest schema/layout version handled by this module.
pub const LATEST_SCHEMA_VERSION: u32 = 7;

const SENTINEL_REL_PATH: &str = "database/.schema_version";

pub fn sentinel_path(profile_root: &Path) -> PathBuf {
    profile_root.join(SENTINEL_REL_PATH)
}

pub fn read_version(profile_root: &Path) -> u32 {
    std::fs::read_to_string(sentinel_path(profile_root))
        .ok()
        .and_then(|raw| raw.trim().parse::<u32>().ok())
        .unwrap_or(0)
}

fn write_version(profile_root: &Path, version: u32) -> Result<()> {
    let path = sentinel_path(profile_root);
    dwo_platform::atomic_file::write_sync(&path, format!("{version}\n").as_bytes())
        .with_context(|| format!("write migration sentinel {}", path.display()))
}

/// Run any pending legacy migrations for `profile_root` in version order.
///
/// When `database/.schema_version` is already at [`LATEST_SCHEMA_VERSION`],
/// this returns immediately after a single file read.
pub async fn run_if_needed(profile_root: &Path) -> Result<()> {
    let mut version = read_version(profile_root);
    if version >= LATEST_SCHEMA_VERSION {
        return Ok(());
    }

    if version < 1 {
        v1_profile_layout::run(profile_root).await?;
        version = 1;
        write_version(profile_root, version)?;
    }

    if version < 2 {
        v2_sqlite_layout::run(profile_root)?;
        version = 2;
        write_version(profile_root, version)?;
    }

    if version < 3 {
        v3_schedule_schema::run(profile_root)?;
        version = 3;
        write_version(profile_root, version)?;
    }

    if version < 4 {
        v4_pairing_backfill::run(profile_root).await?;
        version = 4;
        write_version(profile_root, version)?;
    }

    if version < 5 {
        v5_agents_layout::run(profile_root).await?;
        version = 5;
        write_version(profile_root, version)?;
    }

    if version < 6 {
        v6_catalog_and_providers::run(profile_root).await?;
        version = 6;
        write_version(profile_root, version)?;
    }

    if version < 7 {
        v7_deepseek_v4_pro_tools::run(profile_root).await?;
        version = 7;
        write_version(profile_root, version)?;
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn run_if_needed_advances_sentinel_and_skips_when_current() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("profile.yaml"), "policyMode: confirm\n").unwrap();

        assert_eq!(read_version(root.path()), 0);
        run_if_needed(root.path()).await.unwrap();
        assert_eq!(read_version(root.path()), LATEST_SCHEMA_VERSION);

        // Once at latest version, planting a legacy dir must not be scanned/touched.
        let planted = root.path().join("resource/providers");
        std::fs::create_dir_all(&planted).unwrap();
        std::fs::write(
            planted.join("ignored.yaml"),
            "baseUrl: https://example.com\n",
        )
        .unwrap();
        run_if_needed(root.path()).await.unwrap();
        assert!(planted.join("ignored.yaml").is_file());
    }

    #[tokio::test]
    async fn run_if_needed_upgrades_v0_profile_with_legacy_external_rule_files() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(
            root.path().join("profile.yaml"),
            "policyMode: full_access\nexternalSkillsDirs: []\nexternalRuleFiles: []\n",
        )
        .unwrap();

        run_if_needed(root.path()).await.unwrap();
        assert_eq!(read_version(root.path()), LATEST_SCHEMA_VERSION);
        let config = dwo_agent_service::AgentProfileConfig::load(root.path()).unwrap();
        assert_eq!(
            config.policy_mode,
            dwo_agent_service::SessionMode::FullAccess
        );
    }
}
