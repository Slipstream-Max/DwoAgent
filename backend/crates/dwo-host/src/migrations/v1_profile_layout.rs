//! v1: Migrate pre-existing profile layouts (`resource/{providers,models}`,
//! root-level `{providers,models}`, root `onboarding.json`), plaintext
//! provider `apiKey` fields, and inline `profile.yaml` providers into `config/`
//! and `secrets/providers/`.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use dwo_agent_service::{
    LEGACY_ONBOARDING_FILE, MODEL_CATALOG_FILE, MODEL_EXTRA_FILE, PROVIDERS_DIR,
};
use serde_json::{Map, Value};

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct LegacyLayoutMigration {
    pub providers_moved: usize,
    pub model_families_merged: usize,
    pub catalog_moved: bool,
    pub onboarding_moved: bool,
}

impl LegacyLayoutMigration {
    pub fn any(&self) -> bool {
        self.providers_moved > 0
            || self.model_families_merged > 0
            || self.catalog_moved
            || self.onboarding_moved
    }
}

pub async fn run(profile_root: &Path) -> Result<()> {
    match migrate_legacy_profile_layout(profile_root) {
        Ok(report) if report.any() => tracing::info!(
            providers = report.providers_moved,
            model_families = report.model_families_merged,
            catalog = report.catalog_moved,
            onboarding = report.onboarding_moved,
            "migrated legacy profile files into config/"
        ),
        Ok(_) => {}
        Err(error) => tracing::warn!(
            error = %format!("{error:#}"),
            "failed to migrate legacy profile layout"
        ),
    }

    migrate_profile_yaml_secrets_and_inline_providers(profile_root).await?;
    Ok(())
}

/// Migrate pre-existing profile layouts (`resource/{providers,models}`,
/// root-level `{providers,models}`, and root `onboarding.json`) into
/// `config/{providers,models,onboarding.json}`.
/// Idempotent: never overwrites files already present in the new locations.
pub fn migrate_legacy_profile_layout(root: &Path) -> Result<LegacyLayoutMigration> {
    let mut report = LegacyLayoutMigration::default();

    // 1. resource/providers/* and providers/* -> config/providers/*
    let target_providers = root.join(PROVIDERS_DIR);
    for legacy_rel in ["resource/providers", "providers"] {
        let legacy_providers = root.join(legacy_rel);
        if !legacy_providers.is_dir() {
            continue;
        }
        let mut entries: Vec<PathBuf> = std::fs::read_dir(&legacy_providers)?
            .filter_map(|e| e.ok().map(|e| e.path()))
            .collect();
        entries.sort();
        for src in entries {
            if !src.is_file() {
                continue;
            }
            let Some(name) = src.file_name() else {
                continue;
            };
            std::fs::create_dir_all(&target_providers)?;
            let dst = target_providers.join(name);
            if !dst.exists() {
                move_entry(&src, &dst)?;
                report.providers_moved += 1;
            }
        }
        remove_dir_if_empty(&legacy_providers);
    }

    // 2a. resource/models/*.yaml -> merged into config/models/model-extra.yaml
    let extra_path = root.join(MODEL_EXTRA_FILE);
    let legacy_resource_models = root.join("resource/models");
    if legacy_resource_models.is_dir() {
        let mut files: Vec<PathBuf> = std::fs::read_dir(&legacy_resource_models)?
            .filter_map(|e| e.ok().map(|e| e.path()))
            .filter(|p| {
                p.is_file()
                    && p.extension()
                        .and_then(|e| e.to_str())
                        .is_some_and(|e| matches!(e, "yaml" | "yml"))
            })
            .collect();
        files.sort();
        if !files.is_empty() {
            let mut families = read_extra_families_raw(&extra_path);
            let mut migrated_files = Vec::new();
            for src in files {
                let Some(family) = src.file_stem().and_then(|s| s.to_str()) else {
                    continue;
                };
                if families.contains_key(family) {
                    continue;
                }
                let raw = std::fs::read_to_string(&src)?;
                let spec: Value = serde_saphyr::from_str(&raw)?;
                families.insert(family.to_string(), spec);
                migrated_files.push(src);
                report.model_families_merged += 1;
            }
            if !migrated_files.is_empty() {
                write_extra_families_raw(&extra_path, &families)?;
                for src in migrated_files {
                    let _ = std::fs::remove_file(src);
                }
            }
        }
        remove_dir_if_empty(&legacy_resource_models);
    }

    // 2b. root models/model-extra.yaml & models/model-catalog.yaml -> config/models/*
    let legacy_root_models = root.join("models");
    if legacy_root_models.is_dir() {
        let legacy_extra = legacy_root_models.join("model-extra.yaml");
        if legacy_extra.is_file() {
            let incoming = read_extra_families_raw(&legacy_extra);
            if !extra_path.exists() {
                if let Some(parent) = extra_path.parent() {
                    std::fs::create_dir_all(parent)?;
                }
                move_entry(&legacy_extra, &extra_path)?;
                report.model_families_merged += incoming.len().max(1);
            } else {
                let mut families = read_extra_families_raw(&extra_path);
                let mut merged = 0usize;
                for (family, spec) in incoming {
                    if !families.contains_key(&family) {
                        families.insert(family, spec);
                        merged += 1;
                    }
                }
                if merged > 0 {
                    write_extra_families_raw(&extra_path, &families)?;
                    report.model_families_merged += merged;
                }
                let _ = std::fs::remove_file(&legacy_extra);
            }
        }
        let legacy_catalog = legacy_root_models.join("model-catalog.yaml");
        let target_catalog = root.join(MODEL_CATALOG_FILE);
        if legacy_catalog.is_file() && !target_catalog.exists() {
            if let Some(parent) = target_catalog.parent() {
                std::fs::create_dir_all(parent)?;
            }
            move_entry(&legacy_catalog, &target_catalog)?;
            report.catalog_moved = true;
        }
        remove_dir_if_empty(&legacy_root_models);
    }

    // 3. root onboarding.json -> config/onboarding.json
    let legacy_onboarding = root.join("onboarding.json");
    let target_onboarding = root.join(LEGACY_ONBOARDING_FILE);
    if legacy_onboarding.is_file() && !target_onboarding.exists() {
        if let Some(parent) = target_onboarding.parent() {
            std::fs::create_dir_all(parent)?;
        }
        move_entry(&legacy_onboarding, &target_onboarding)?;
        report.onboarding_moved = true;
    }

    Ok(report)
}

/// Move legacy plaintext provider keys out of `profile.yaml` into encrypted
/// `secrets/providers/<id>.secret` files, and split legacy inline
/// `model.providers` out of `profile.yaml` into `config/providers/<id>.yaml`.
///
/// Parses `profile.yaml` dynamically as a generic value rather than the strict
/// current `AgentProfileConfig` so pre-v5 legacy fields (such as removed
/// `externalRuleFiles`) never block `v1` before later migrations strip them.
async fn migrate_profile_yaml_secrets_and_inline_providers(profile_root: &Path) -> Result<()> {
    let path = profile_root.join("profile.yaml");
    if !path.is_file() {
        return Ok(());
    }
    let source = std::fs::read_to_string(&path)
        .with_context(|| format!("read profile {}", path.display()))?;
    let mut doc: serde_json::Value =
        serde_saphyr::from_str(&source).context("parse profile for secret migration")?;
    let Some(raw_providers) = doc
        .as_object_mut()
        .and_then(|root| root.get_mut("model"))
        .and_then(serde_json::Value::as_object_mut)
        .and_then(|model| model.remove("providers"))
    else {
        return Ok(());
    };
    if raw_providers.is_null() || raw_providers.as_object().is_some_and(|map| map.is_empty()) {
        return Ok(());
    }
    let Some(raw_entries) = raw_providers.as_object() else {
        return Ok(());
    };
    let mut inline_providers: Map<String, Value> = Map::new();
    for (id, entry) in raw_entries {
        let obj = entry.as_object().cloned().unwrap_or_default();
        inline_providers.insert(id.clone(), Value::Object(obj));
    }

    let mut secrets_changed = false;
    for (provider, entry) in &mut inline_providers {
        let Some(obj) = entry.as_object_mut() else {
            continue;
        };
        let Some(key) = obj
            .remove("apiKey")
            .and_then(|v| v.as_str().map(str::trim).map(str::to_owned))
            .filter(|key| !key.is_empty())
        else {
            continue;
        };
        let protected = dwo_platform::secret::protect(key.as_bytes())?;
        let secret_path = profile_root
            .join("secrets/providers")
            .join(format!("{provider}.secret"));
        dwo_platform::atomic_file::write_private(&secret_path, protected).await?;
        obj.insert("apiKeyRef".to_string(), Value::String(provider.clone()));
        obj.remove("apiKeyEnv");
        secrets_changed = true;
    }

    let has_inline_providers = !inline_providers.is_empty();
    if has_inline_providers {
        let providers_dir = profile_root.join(PROVIDERS_DIR);
        tokio::fs::create_dir_all(&providers_dir).await?;
        for (id, provider) in inline_providers {
            let file_path = providers_dir.join(format!("{id}.yaml"));
            if file_path.exists() {
                continue;
            }
            let yaml = serde_saphyr::to_string(&provider)?;
            dwo_platform::atomic_file::write_private(&file_path, yaml.into_bytes()).await?;
        }
    }

    if secrets_changed || has_inline_providers {
        if let Some(root) = doc.as_object_mut()
            && root
                .get("model")
                .and_then(serde_json::Value::as_object)
                .is_some_and(|model| model.is_empty())
        {
            root.remove("model");
        }
        let mut serialized = serde_saphyr::to_string(&doc)?;
        if !serialized.ends_with('\n') {
            serialized.push('\n');
        }
        dwo_platform::atomic_file::write_private(&path, serialized.into_bytes()).await?;
        if secrets_changed {
            tracing::info!(
                event = "profile.secrets_migrated",
                "moved plaintext provider keys into machine-key secret files"
            );
        }
        if has_inline_providers {
            tracing::info!("split legacy providers into config/providers/<id>.yaml");
        }
    }
    Ok(())
}

fn read_extra_families_raw(path: &Path) -> Map<String, Value> {
    let Ok(raw) = std::fs::read_to_string(path) else {
        return Map::new();
    };
    let Ok(doc) = serde_saphyr::from_str::<Value>(&raw) else {
        return Map::new();
    };
    doc.get("families")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default()
}

fn write_extra_families_raw(path: &Path, families: &Map<String, Value>) -> Result<()> {
    let mut root = Map::new();
    root.insert("families".to_string(), Value::Object(families.clone()));
    let mut yaml = serde_saphyr::to_string(&Value::Object(root))?;
    if !yaml.ends_with('\n') {
        yaml.push('\n');
    }
    dwo_platform::atomic_file::write_sync(path, yaml.as_bytes())?;
    Ok(())
}

fn move_entry(src: &Path, dst: &Path) -> std::io::Result<()> {
    match std::fs::rename(src, dst) {
        Ok(()) => Ok(()),
        Err(_) if src.is_file() => {
            std::fs::copy(src, dst)?;
            std::fs::remove_file(src)
        }
        Err(err) => Err(err),
    }
}

fn remove_dir_if_empty(dir: &Path) {
    if let Ok(mut iter) = std::fs::read_dir(dir)
        && iter.next().is_none()
    {
        let _ = std::fs::remove_dir(dir);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrate_legacy_profile_layout_moves_providers_models_and_onboarding() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join("resource/providers")).unwrap();
        std::fs::create_dir_all(root.path().join("resource/models")).unwrap();
        std::fs::create_dir_all(root.path().join("resource/tunnels/demo")).unwrap();
        std::fs::write(
            root.path().join("resource/providers/gateway.yaml"),
            "baseUrl: https://gateway.example.com/v1\n",
        )
        .unwrap();
        std::fs::write(
            root.path().join("resource/models/minimax.yaml"),
            "models:\n  m2:\n    contextWindowTokens: 128000\n    maxOutputTokens: 16384\n",
        )
        .unwrap();
        std::fs::write(
            root.path().join("resource/tunnels/demo/demo.yaml"),
            "name: demo\n",
        )
        .unwrap();
        std::fs::write(
            root.path().join("onboarding.json"),
            "{\"done\":true,\"skipped\":false}\n",
        )
        .unwrap();

        let report = migrate_legacy_profile_layout(root.path()).unwrap();
        assert_eq!(report.providers_moved, 1);
        assert_eq!(report.model_families_merged, 1);
        assert!(report.onboarding_moved);
        assert!(root.path().join("config/providers/gateway.yaml").is_file());
        assert!(root.path().join("config/models/model-extra.yaml").is_file());
        assert!(root.path().join("resource/tunnels/demo/demo.yaml").is_file());
        assert!(root.path().join("config/onboarding.json").is_file());
        assert!(!root.path().join("resource/providers").exists());
        assert!(!root.path().join("resource/models").exists());
        assert!(!root.path().join("config/tunnels").exists());
        assert!(!root.path().join("onboarding.json").exists());

        // Idempotent second run.
        let second = migrate_legacy_profile_layout(root.path()).unwrap();
        assert!(!second.any());
    }

    #[test]
    fn migrate_legacy_profile_layout_also_moves_root_level_config_dirs() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join("providers")).unwrap();
        std::fs::create_dir_all(root.path().join("models")).unwrap();
        std::fs::create_dir_all(root.path().join("tunnels/cf")).unwrap();
        std::fs::write(
            root.path().join("providers/openai.yaml"),
            "baseUrl: https://api.openai.com/v1\n",
        )
        .unwrap();
        std::fs::write(
            root.path().join("models/model-extra.yaml"),
            "families:\n  custom:\n    models:\n      m1:\n        contextWindowTokens: 64000\n        maxOutputTokens: 8192\n",
        )
        .unwrap();
        std::fs::write(
            root.path().join("models/model-catalog.yaml"),
            "schemaVersion: 1\nmodels: {}\n",
        )
        .unwrap();
        std::fs::write(root.path().join("tunnels/cf/cf.yaml"), "name: cf\n").unwrap();

        let report = migrate_legacy_profile_layout(root.path()).unwrap();
        assert_eq!(report.providers_moved, 1);
        assert_eq!(report.model_families_merged, 1);
        assert!(report.catalog_moved);
        assert!(root.path().join("config/providers/openai.yaml").is_file());
        assert!(root.path().join("config/models/model-extra.yaml").is_file());
        assert!(
            root.path()
                .join("config/models/model-catalog.yaml")
                .is_file()
        );
        assert!(root.path().join("tunnels/cf/cf.yaml").is_file());
        assert!(!root.path().join("providers").exists());
        assert!(!root.path().join("models").exists());
        assert!(!root.path().join("config/tunnels").exists());
    }
}
