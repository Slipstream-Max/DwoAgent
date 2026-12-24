//! v5: Consolidate profile customizations under `.agents/` (`SYSTEM.md`,
//! `AGENTS.md`, `skills/`), convert `.disabled/` skill folders into
//! `profile.yaml`'s `disabledSkills` list, remove legacy `externalRuleFiles`,
//! and merge `config/onboarding.json` into `config/client-prefs.json`.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use dwo_agent_service::{
    AGENTS_RULES_FILE, CLIENT_PREFS_FILE, LEGACY_ONBOARDING_FILE, SKILLS_DIR, SYSTEM_PROMPT_FILE,
};
use serde_json::{Map, Value, json};

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct AgentsLayoutMigration {
    pub system_prompt_moved: bool,
    pub agents_rules_moved: bool,
    pub skills_moved: usize,
    pub disabled_skills_migrated: usize,
    pub onboarding_merged: bool,
    pub profile_yaml_updated: bool,
}

impl AgentsLayoutMigration {
    pub fn any(&self) -> bool {
        self.system_prompt_moved
            || self.agents_rules_moved
            || self.skills_moved > 0
            || self.disabled_skills_migrated > 0
            || self.onboarding_merged
            || self.profile_yaml_updated
    }
}

pub async fn run(profile_root: &Path) -> Result<()> {
    let report = migrate_agents_layout(profile_root)?;
    if report.any() {
        tracing::info!(
            system_prompt = report.system_prompt_moved,
            agents_rules = report.agents_rules_moved,
            skills = report.skills_moved,
            disabled_skills = report.disabled_skills_migrated,
            onboarding = report.onboarding_merged,
            profile_yaml = report.profile_yaml_updated,
            "migrated profile customization layout into .agents/ and client-prefs.json"
        );
    }
    Ok(())
}

/// Idempotent migration from `resource/{prompts,skills}` + `config/onboarding.json`
/// into `.agents/{SYSTEM.md,AGENTS.md,skills}` + `config/client-prefs.json`.
pub fn migrate_agents_layout(root: &Path) -> Result<AgentsLayoutMigration> {
    let mut report = AgentsLayoutMigration::default();

    // 1. resource/prompts/System.md -> .agents/SYSTEM.md
    let legacy_system = root.join("resource/prompts/System.md");
    let target_system = root.join(SYSTEM_PROMPT_FILE);
    if legacy_system.is_file() {
        if !target_system.exists() {
            move_entry(&legacy_system, &target_system)?;
            report.system_prompt_moved = true;
        } else {
            let _ = std::fs::remove_file(&legacy_system);
        }
    }

    // 2. resource/prompts/AGENTS.md -> .agents/AGENTS.md
    let legacy_agents = root.join("resource/prompts/AGENTS.md");
    let target_agents = root.join(AGENTS_RULES_FILE);
    if legacy_agents.is_file() {
        if !target_agents.exists() {
            move_entry(&legacy_agents, &target_agents)?;
            report.agents_rules_moved = true;
        } else {
            let _ = std::fs::remove_file(&legacy_agents);
        }
    }

    // 3. resource/skills/* -> .agents/skills/* (and .disabled/* -> .agents/skills/* + disabledSkills)
    let target_skills = root.join(SKILLS_DIR);
    let legacy_skills = root.join("resource/skills");
    let mut migrated_disabled_ids: Vec<String> = Vec::new();
    if legacy_skills.is_dir() {
        let mut entries: Vec<PathBuf> = std::fs::read_dir(&legacy_skills)?
            .filter_map(|entry| entry.ok().map(|entry| entry.path()))
            .collect();
        entries.sort();
        for src in entries {
            let Some(name_os) = src.file_name() else {
                continue;
            };
            let name = name_os.to_string_lossy();
            if name.eq_ignore_ascii_case(".disabled") {
                continue;
            }
            let dst = target_skills.join(name_os);
            if !dst.exists() {
                move_entry(&src, &dst)?;
                report.skills_moved += 1;
            }
        }
        let legacy_disabled = legacy_skills.join(".disabled");
        if legacy_disabled.is_dir() {
            let mut disabled_entries: Vec<PathBuf> = std::fs::read_dir(&legacy_disabled)?
                .filter_map(|entry| entry.ok().map(|entry| entry.path()))
                .collect();
            disabled_entries.sort();
            for src in disabled_entries {
                if !src.is_dir() {
                    continue;
                }
                let Some(name_os) = src.file_name() else {
                    continue;
                };
                let name = name_os.to_string_lossy().into_owned();
                let dst = target_skills.join(name_os);
                if !dst.exists() {
                    move_entry(&src, &dst)?;
                }
                migrated_disabled_ids.push(dwo_context::managed_skill_id(&name));
                report.disabled_skills_migrated += 1;
            }
            remove_dir_if_empty(&legacy_disabled);
        }
    }

    // Also handle any `.agents/skills/.disabled/*` if present.
    let target_disabled = target_skills.join(".disabled");
    if target_disabled.is_dir() {
        let mut disabled_entries: Vec<PathBuf> = std::fs::read_dir(&target_disabled)?
            .filter_map(|entry| entry.ok().map(|entry| entry.path()))
            .collect();
        disabled_entries.sort();
        for src in disabled_entries {
            if !src.is_dir() {
                continue;
            }
            let Some(name_os) = src.file_name() else {
                continue;
            };
            let name = name_os.to_string_lossy().into_owned();
            let dst = target_skills.join(name_os);
            if !dst.exists() {
                move_entry(&src, &dst)?;
            }
            migrated_disabled_ids.push(dwo_context::managed_skill_id(&name));
            report.disabled_skills_migrated += 1;
        }
        remove_dir_if_empty(&target_disabled);
    }

    // 4. Clean up empty legacy resource directories.
    remove_dir_if_empty(&root.join("resource/prompts"));
    remove_dir_if_empty(&root.join("resource/skills"));
    remove_dir_if_empty(&root.join("resource"));

    // 5. Merge config/onboarding.json (or root onboarding.json) into config/client-prefs.json.
    report.onboarding_merged = merge_onboarding_into_client_prefs(root)?;

    // 6. Strip externalRuleFiles and merge disabledSkills in profile.yaml.
    report.profile_yaml_updated = update_profile_yaml(root, &migrated_disabled_ids)?;

    Ok(report)
}

fn merge_onboarding_into_client_prefs(root: &Path) -> Result<bool> {
    let config_onboarding = root.join(LEGACY_ONBOARDING_FILE);
    let root_onboarding = root.join("onboarding.json");
    let source = if config_onboarding.is_file() {
        Some(config_onboarding.clone())
    } else if root_onboarding.is_file() {
        Some(root_onboarding.clone())
    } else {
        None
    };
    let Some(source_path) = source else {
        return Ok(false);
    };
    let raw =
        std::fs::read(&source_path).with_context(|| format!("read {}", source_path.display()))?;
    let parsed: Value = serde_json::from_slice(&raw).unwrap_or_else(|_| json!({}));
    let done = parsed.get("done").and_then(Value::as_bool).unwrap_or(false);
    let skipped = parsed
        .get("skipped")
        .and_then(Value::as_bool)
        .unwrap_or(false);

    let prefs_path = root.join(CLIENT_PREFS_FILE);
    let mut prefs_obj = match std::fs::read(&prefs_path) {
        Ok(bytes) => serde_json::from_slice::<Value>(&bytes)
            .ok()
            .and_then(|value| value.as_object().cloned())
            .unwrap_or_default(),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Map::new(),
        Err(error) => return Err(error).with_context(|| format!("read {}", prefs_path.display())),
    };
    if !prefs_obj.contains_key("onboarding") {
        prefs_obj.insert(
            "onboarding".to_string(),
            json!({
                "done": done,
                "skipped": skipped,
            }),
        );
        if let Some(parent) = prefs_path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let bytes = serde_json::to_vec_pretty(&Value::Object(prefs_obj))?;
        dwo_platform::atomic_file::write_sync(&prefs_path, &bytes)
            .with_context(|| format!("write {}", prefs_path.display()))?;
    }
    if config_onboarding.is_file() {
        let _ = std::fs::remove_file(&config_onboarding);
    }
    if root_onboarding.is_file() {
        let _ = std::fs::remove_file(&root_onboarding);
    }
    Ok(true)
}

fn update_profile_yaml(root: &Path, migrated_disabled_ids: &[String]) -> Result<bool> {
    let profile_path = root.join("profile.yaml");
    if !profile_path.is_file() {
        return Ok(false);
    }
    let raw = std::fs::read_to_string(&profile_path)
        .with_context(|| format!("read {}", profile_path.display()))?;
    let mut value: Value = match serde_saphyr::from_str(&raw) {
        Ok(value) => value,
        Err(_) => return Ok(false),
    };
    let Some(map) = value.as_object_mut() else {
        return Ok(false);
    };
    let mut changed = false;
    if map.remove("externalRuleFiles").is_some() {
        changed = true;
    }
    if !migrated_disabled_ids.is_empty() {
        let mut existing: Vec<String> = map
            .get("disabledSkills")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .filter_map(|item| item.as_str().map(ToOwned::to_owned))
                    .collect()
            })
            .unwrap_or_default();
        let mut seen: HashSet<String> = existing
            .iter()
            .map(|id| dwo_context::normalize_skill_id(id))
            .collect();
        for id in migrated_disabled_ids {
            let norm = dwo_context::normalize_skill_id(id);
            if seen.insert(norm) {
                existing.push(id.clone());
                changed = true;
            }
        }
        if changed {
            map.insert(
                "disabledSkills".to_string(),
                Value::Array(existing.into_iter().map(Value::String).collect()),
            );
        }
    }
    if changed {
        let updated = serde_saphyr::to_string(&value)?;
        dwo_platform::atomic_file::write_sync(&profile_path, updated.as_bytes())
            .with_context(|| format!("write {}", profile_path.display()))?;
    }
    Ok(changed)
}

fn move_entry(src: &Path, dst: &Path) -> Result<()> {
    if let Some(parent) = dst.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if std::fs::rename(src, dst).is_ok() {
        return Ok(());
    }
    if src.is_dir() {
        copy_dir_recursive(src, dst)?;
        std::fs::remove_dir_all(src)?;
    } else {
        std::fs::copy(src, dst)?;
        std::fs::remove_file(src)?;
    }
    Ok(())
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> Result<()> {
    std::fs::create_dir_all(dst)?;
    for entry in std::fs::read_dir(src)? {
        let entry = entry?;
        let s = entry.path();
        let d = dst.join(entry.file_name());
        if s.is_dir() {
            copy_dir_recursive(&s, &d)?;
        } else if s.is_file() {
            std::fs::copy(&s, &d)?;
        }
    }
    Ok(())
}

fn remove_dir_if_empty(dir: &Path) {
    if dir.is_dir()
        && std::fs::read_dir(dir)
            .map(|mut iter| iter.next().is_none())
            .unwrap_or(false)
    {
        let _ = std::fs::remove_dir(dir);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrates_resource_prompts_skills_disabled_onboarding_and_profile_yaml_idempotently() {
        let root = tempfile::tempdir().unwrap();
        let p = root.path();

        std::fs::create_dir_all(p.join("resource/prompts")).unwrap();
        std::fs::create_dir_all(p.join("resource/skills/alpha")).unwrap();
        std::fs::create_dir_all(p.join("resource/skills/.disabled/beta")).unwrap();
        std::fs::create_dir_all(p.join("config")).unwrap();

        std::fs::write(p.join("resource/prompts/System.md"), "Custom sys").unwrap();
        std::fs::write(p.join("resource/prompts/AGENTS.md"), "Global rules").unwrap();
        std::fs::write(
            p.join("resource/skills/alpha/SKILL.md"),
            "---\nname: alpha\n---\nhi",
        )
        .unwrap();
        std::fs::write(
            p.join("resource/skills/.disabled/beta/SKILL.md"),
            "---\nname: beta\n---\nhi",
        )
        .unwrap();
        std::fs::write(
            p.join("config/client-prefs.json"),
            r#"{"pinnedSessionIds":["s1"],"projectOrder":[],"boardOrder":{}}"#,
        )
        .unwrap();
        std::fs::write(
            p.join("config/onboarding.json"),
            r#"{"done":true,"skipped":false}"#,
        )
        .unwrap();
        std::fs::write(
            p.join("profile.yaml"),
            "policyMode: confirm\nexternalSkillsDirs: []\nexternalRuleFiles:\n  - legacy.md\n",
        )
        .unwrap();

        let first = migrate_agents_layout(p).unwrap();
        assert!(first.system_prompt_moved);
        assert!(first.agents_rules_moved);
        assert_eq!(first.skills_moved, 1);
        assert_eq!(first.disabled_skills_migrated, 1);
        assert!(first.onboarding_merged);
        assert!(first.profile_yaml_updated);

        assert_eq!(
            std::fs::read_to_string(p.join(".agents/SYSTEM.md")).unwrap(),
            "Custom sys"
        );
        assert_eq!(
            std::fs::read_to_string(p.join(".agents/AGENTS.md")).unwrap(),
            "Global rules"
        );
        assert!(p.join(".agents/skills/alpha/SKILL.md").is_file());
        assert!(p.join(".agents/skills/beta/SKILL.md").is_file());
        assert!(!p.join("resource").exists());
        assert!(!p.join("config/onboarding.json").exists());

        let prefs: Value =
            serde_json::from_slice(&std::fs::read(p.join("config/client-prefs.json")).unwrap())
                .unwrap();
        assert_eq!(prefs["pinnedSessionIds"], json!(["s1"]));
        assert_eq!(prefs["onboarding"], json!({"done": true, "skipped": false}));

        let config = dwo_agent_service::AgentProfileConfig::load(p).unwrap();
        assert_eq!(config.disabled_skills, vec!["managed:beta".to_string()]);

        // Second run is a clean no-op.
        let second = migrate_agents_layout(p).unwrap();
        assert!(!second.any());
    }
}
