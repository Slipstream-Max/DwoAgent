use std::path::Path;

use anyhow::Result;
use serde_json::json;

use crate::{DEFAULT_PROFILE, output};

pub(super) fn ensure_initialized(profile_root: &Path) -> Result<()> {
    if profile_root.join("profile.yaml").is_file() {
        let _ = std::fs::create_dir_all(profile_root.join(dwo_paths::PROVIDERS_DIR));
        let _ = std::fs::create_dir_all(profile_root.join(dwo_paths::MODELS_DIR));
        let _ = std::fs::create_dir_all(profile_root.join(dwo_paths::AGENTS_DIR));
        let _ = std::fs::create_dir_all(profile_root.join(dwo_paths::SKILLS_DIR));
        let _ = std::fs::create_dir_all(profile_root.join(dwo_paths::DATABASE_DIR));
        let _ = std::fs::create_dir_all(profile_root.join("secrets/tunnels"));
        let _ = seed_bundled_resources(profile_root);
        return Ok(());
    }
    initialize_files(profile_root)
}

pub(super) fn initialize(profile_root: &Path, as_json: bool) -> Result<()> {
    initialize_files(profile_root)?;

    if as_json {
        output::line(format_args!(
            "{}",
            json!({"profile": profile_root, "config": profile_root.join("profile.yaml")})
        ))?;
    } else {
        output::line(format_args!(
            "Initialized profile at {}",
            profile_root.display()
        ))?;
    }
    Ok(())
}

fn initialize_files(profile_root: &Path) -> Result<()> {
    let is_new_profile = !profile_root.join("profile.yaml").exists();
    for directory in [
        dwo_paths::PROVIDERS_DIR,
        dwo_paths::MODELS_DIR,
        dwo_paths::AGENTS_DIR,
        dwo_paths::SKILLS_DIR,
        dwo_paths::DATABASE_DIR,
        "secrets/providers",
        "secrets/channels",
        "secrets/tunnels",
        "runtime/workspaces",
        "runtime/attachments",
        "logs",
    ] {
        std::fs::create_dir_all(profile_root.join(directory))?;
    }
    // Secrets must not be listable by other users on the host.
    for directory in [
        "secrets",
        "secrets/providers",
        "secrets/channels",
        "secrets/tunnels",
    ] {
        dwo_platform::atomic_file::restrict_private_dir(&profile_root.join(directory))?;
    }

    write_if_missing(&profile_root.join("profile.yaml"), DEFAULT_PROFILE)?;
    write_if_missing(
        &profile_root.join(dwo_paths::SYSTEM_PROMPT_FILE),
        "You are a coding agent. Work carefully and report concrete results.\n",
    )?;
    write_if_missing(&profile_root.join(dwo_paths::AGENTS_RULES_FILE), "")?;
    write_if_missing(
        &profile_root.join(dwo_paths::CLIENT_PREFS_FILE),
        if is_new_profile {
            "{\"pinnedSessionIds\":[],\"projectOrder\":[],\"boardOrder\":{},\"onboarding\":{\"done\":false,\"skipped\":false}}\n"
        } else {
            "{\"pinnedSessionIds\":[],\"projectOrder\":[],\"boardOrder\":{},\"onboarding\":{\"done\":true,\"skipped\":false}}\n"
        },
    )?;
    seed_bundled_resources(profile_root)?;
    Ok(())
}

/// Copy bundled resources (`dwo-docs` skill
/// and the factory `models/model-catalog.yaml` snapshot) from `<install>/resources/`
/// into the profile if present on disk. User files are never overwritten; the
/// catalog snapshot is only upgraded when the bundled copy has a strictly newer `updatedAt`.
fn seed_bundled_resources(profile_root: &Path) -> Result<()> {
    let Some(source_root) =
        dwo_model_client::catalog_store::bundled_resource_dirs().find(|dir| dir.is_dir())
    else {
        return Ok(());
    };
    let skills = source_root.join("skills");
    if skills.is_dir() {
        copy_dir_missing(&skills, &profile_root.join(dwo_paths::SKILLS_DIR))?;
    }
    let bundled_catalog = source_root.join(dwo_model_client::BUNDLED_MODEL_CATALOG_REL_PATH);
    let dst_catalog = profile_root.join(dwo_model_client::MODEL_CATALOG_REL_PATH);
    dwo_model_client::seed_bundled_catalog_preserving_profiles(
        profile_root,
        &bundled_catalog,
        &dst_catalog,
    )?;
    let bundled_providers = source_root.join(dwo_model_client::BUNDLED_PROVIDER_CATALOG_REL_PATH);
    let dst_providers = profile_root.join(dwo_model_client::PROVIDER_CATALOG_REL_PATH);
    if dwo_model_client::should_seed_provider_catalog(&bundled_providers, &dst_providers) {
        if let Some(parent) = dst_providers.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::copy(&bundled_providers, &dst_providers)?;
    }
    Ok(())
}

fn copy_dir_missing(src: &Path, dst: &Path) -> Result<()> {
    std::fs::create_dir_all(dst)?;
    for entry in std::fs::read_dir(src)? {
        let entry = entry?;
        let src_path = entry.path();
        let dst_path = dst.join(entry.file_name());
        if src_path.is_dir() {
            copy_dir_missing(&src_path, &dst_path)?;
        } else if src_path.is_file() && !dst_path.exists() {
            std::fs::copy(&src_path, &dst_path)?;
        }
    }
    Ok(())
}

fn write_if_missing(path: &Path, content: &str) -> Result<()> {
    if !path.exists() {
        std::fs::write(path, content)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn initialize_is_idempotent_and_preserves_user_files() {
        let directory = tempfile::tempdir().unwrap();
        let root = directory.path().join("profile");
        std::fs::create_dir_all(root.join(".agents")).unwrap();
        std::fs::write(root.join("profile.yaml"), "user settings\n").unwrap();
        std::fs::write(root.join(".agents/SYSTEM.md"), "custom prompt\n").unwrap();

        initialize(&root, false).unwrap();
        initialize(&root, false).unwrap();

        assert_eq!(
            std::fs::read_to_string(root.join("profile.yaml")).unwrap(),
            "user settings\n"
        );
        assert_eq!(
            std::fs::read_to_string(root.join(".agents/SYSTEM.md")).unwrap(),
            "custom prompt\n"
        );
        assert!(!root.join("config/tunnels").exists());
        for path in [
            "config/providers",
            "config/models",
            ".agents/skills",
            "database",
            "secrets/providers",
            "secrets/channels",
            "logs",
        ] {
            assert!(root.join(path).is_dir(), "missing {path}");
        }
        assert!(
            !root.join("bin").exists(),
            "profiles must not contain a bin directory"
        );
        let prefs: serde_json::Value = serde_json::from_slice(
            &std::fs::read(root.join(dwo_paths::CLIENT_PREFS_FILE)).unwrap(),
        )
        .unwrap();
        assert_eq!(prefs["onboarding"]["done"], true);
    }

    #[test]
    fn initializing_an_existing_profile_does_not_reopen_onboarding() {
        let directory = tempfile::tempdir().unwrap();
        let root = directory.path().join("profile");
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(root.join("profile.yaml"), "existing profile\n").unwrap();

        initialize(&root, false).unwrap();

        let prefs: serde_json::Value = serde_json::from_slice(
            &std::fs::read(root.join(dwo_paths::CLIENT_PREFS_FILE)).unwrap(),
        )
        .unwrap();
        assert_eq!(prefs["onboarding"]["done"], true);
        assert_eq!(
            std::fs::read_to_string(root.join("profile.yaml")).unwrap(),
            "existing profile\n"
        );
    }

    #[test]
    fn a_new_profile_starts_blank_and_requires_onboarding() {
        let directory = tempfile::tempdir().unwrap();
        let root = directory.path().join("profile");

        ensure_initialized(&root).unwrap();

        let profile_yaml = std::fs::read_to_string(root.join("profile.yaml")).unwrap();
        assert!(!profile_yaml.contains("deepseek"), "{profile_yaml}");
        let loaded = dwo_agent_service::load_profile(&root).unwrap();
        assert!(loaded.config.model.providers.is_empty());
        assert!(loaded.config.model.default.is_none());
        let prefs: serde_json::Value = serde_json::from_slice(
            &std::fs::read(root.join(dwo_paths::CLIENT_PREFS_FILE)).unwrap(),
        )
        .unwrap();
        assert_eq!(prefs["onboarding"]["done"], false);
        assert_eq!(prefs["onboarding"]["skipped"], false);

        // Second call is a no-op when profile.yaml already exists.
        std::fs::write(root.join("profile.yaml"), "custom\n").unwrap();
        ensure_initialized(&root).unwrap();
        assert_eq!(
            std::fs::read_to_string(root.join("profile.yaml")).unwrap(),
            "custom\n"
        );
    }

    #[test]
    fn copy_dir_missing_seeds_external_resources_without_overwriting_user_edits() {
        let dir = tempfile::tempdir().unwrap();
        let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../resources");
        assert!(
            src.is_dir(),
            "missing repo resources dir at {}",
            src.display()
        );

        let profile = dir.path().join("profile");
        copy_dir_missing(&src.join("skills"), &profile.join(dwo_paths::SKILLS_DIR)).unwrap();

        let skill_md = profile.join(".agents/skills/dwo-docs/SKILL.md");
        assert!(skill_md.is_file(), "dwo-docs SKILL.md was not seeded");
        assert!(
            profile
                .join(".agents/skills/dwo-docs/references/tunnels.md")
                .is_file()
        );
        assert!(
            !profile
                .join(".agents/skills/dwo-docs/templates/tunnel")
                .exists()
        );

        std::fs::write(&skill_md, "custom").unwrap();
        copy_dir_missing(&src.join("skills"), &profile.join(dwo_paths::SKILLS_DIR)).unwrap();
        assert_eq!(std::fs::read_to_string(&skill_md).unwrap(), "custom");
    }
}
