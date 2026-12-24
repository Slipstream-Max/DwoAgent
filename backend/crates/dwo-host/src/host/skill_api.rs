use std::collections::{BTreeSet, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use anyhow::Result;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use dwo_context::{
    PromptBuildError, SkillSnapshot, SystemPromptBuilder, managed_skill_id, normalize_skill_id,
    scan_skill_source,
};
use serde::Deserialize;
use serde_json::{Value, json};

use super::Host;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SkillAddParam {
    name: String,
    #[serde(default)]
    content: Option<String>,
    #[serde(default)]
    files: Option<Vec<SkillFileParam>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SkillFileParam {
    path: String,
    content_base64: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SkillSetParam {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    name: Option<String>,
    enabled: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SkillDelParam {
    name: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SkillRefAddParam {
    #[serde(default)]
    path: Option<String>,
    #[serde(default)]
    paths: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SkillRefDelParam {
    path: String,
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct SkillListParam {
    session_id: Option<String>,
    cwd: Option<PathBuf>,
}

impl Host {
    pub(crate) async fn dispatch_skill(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let action = method.strip_prefix("skill.").unwrap_or_default();
        match action {
            "list" => {
                let params: SkillListParam = if params.is_null() {
                    SkillListParam::default()
                } else {
                    serde_json::from_value(params)?
                };
                self.skill_list_for(params.session_id.as_deref(), params.cwd.as_deref())
                    .await
            }
            "get" => self.skill_get(params),
            "add" => {
                let params: SkillAddParam = serde_json::from_value(params)?;
                self.skill_add(params).await
            }
            "set" => {
                let params: SkillSetParam = serde_json::from_value(params)?;
                self.skill_set_enabled(params).await
            }
            "del" => {
                let params: SkillDelParam = serde_json::from_value(params)?;
                self.skill_del(params.name).await
            }
            "ref.add" => {
                let params: SkillRefAddParam = serde_json::from_value(params)?;
                self.skill_ref_add(params).await
            }
            "ref.del" => {
                let params: SkillRefDelParam = serde_json::from_value(params)?;
                self.skill_ref_del(params.path).await
            }
            _ => anyhow::bail!("unknown skill action: {action}"),
        }
    }

    pub(super) fn active_skill_snapshots(
        &self,
        cwd: &Path,
    ) -> Result<Vec<SkillSnapshot>, PromptBuildError> {
        let (external, disabled) = {
            let profile = self.profile.read();
            let disabled = profile
                .config
                .disabled_skills
                .iter()
                .map(|id| normalize_skill_id(id))
                .filter(|id| !id.is_empty())
                .collect();
            (profile.config.external_skills_dirs.clone(), disabled)
        };
        skill_snapshots(&self.profile_root, &external, &disabled, cwd)
    }

    pub(crate) fn skill_list(&self) -> Result<Value> {
        self.skill_list_in_cwd(&self.profile_root)
    }

    pub(crate) async fn skill_list_for(
        &self,
        session_id: Option<&str>,
        cwd: Option<&Path>,
    ) -> Result<Value> {
        let effective_cwd = if let Some(id_raw) = session_id {
            let id = dwo_agent_service::SessionId::parse(id_raw.to_string())
                .map_err(anyhow::Error::msg)?;
            self.service.status(&id).await?.record.info.cwd
        } else if let Some(dir) = cwd {
            dir.to_path_buf()
        } else {
            self.profile_root.clone()
        };
        self.skill_list_in_cwd(&effective_cwd)
    }

    fn skill_list_in_cwd(&self, cwd: &Path) -> Result<Value> {
        let (external_configured, disabled_raw) = {
            let profile = self.profile.read();
            (
                profile.config.external_skills_dirs.clone(),
                profile.config.disabled_skills.clone(),
            )
        };
        let disabled_set: HashSet<String> = disabled_raw
            .iter()
            .map(|id| normalize_skill_id(id))
            .filter(|id| !id.is_empty())
            .collect();
        let is_enabled = |id: &str| !disabled_set.contains(&normalize_skill_id(id));

        let managed_root = self.profile_root.join(dwo_agent_service::SKILLS_DIR);
        let managed_canon = managed_root
            .canonicalize()
            .unwrap_or_else(|_| managed_root.clone());

        // 1. Installed (managed) skills under `<profile>/.agents/skills/`.
        let installed_snaps = scan_skill_source(&managed_root, true)?;
        let mut installed = Vec::with_capacity(installed_snaps.len());
        let mut disabled_names = Vec::new();
        let mut disabled_skills = Vec::new();

        for skill in installed_snaps {
            let enabled = is_enabled(&skill.id);
            let dir_name = skill
                .id
                .strip_prefix("managed:")
                .unwrap_or(&skill.name)
                .to_string();
            let entry = skill_entry_json(&skill, true, enabled, "installed", None);
            if !enabled {
                disabled_names.push(dir_name);
                disabled_skills.push(entry.clone());
            }
            installed.push(entry);
        }

        // 2. External referenced paths (each may be a single skill dir or a parent dir).
        let mut external_groups = Vec::with_capacity(external_configured.len());
        for configured in &external_configured {
            let resolved = resolve_external_dir(&self.profile_root, configured);
            let exists = resolved.is_dir();
            let snaps = if exists {
                scan_skill_source(&resolved, false)?
            } else {
                Vec::new()
            };
            let source_label = configured.display().to_string();
            let mut group_skills = Vec::with_capacity(snaps.len());
            for skill in snaps {
                let enabled = is_enabled(&skill.id);
                let entry =
                    skill_entry_json(&skill, false, enabled, "external", Some(&source_label));
                if !enabled {
                    disabled_skills.push(entry.clone());
                }
                group_skills.push(entry);
            }
            external_groups.push(json!({
                "path": source_label,
                "resolvedPath": resolved,
                "exists": exists,
                "skills": group_skills,
            }));
        }

        // 3. Workspace skills under `<cwd>/.agents/skills/` (when distinct from profile root).
        let workspace_root = cwd.join(dwo_agent_service::SKILLS_DIR);
        let workspace_canon = workspace_root
            .canonicalize()
            .unwrap_or_else(|_| workspace_root.clone());
        let mut workspace_skills = Vec::new();
        if workspace_canon != managed_canon && workspace_root.is_dir() {
            let source_label = workspace_root.display().to_string();
            for skill in scan_skill_source(&workspace_root, false)? {
                let enabled = is_enabled(&skill.id);
                let entry =
                    skill_entry_json(&skill, false, enabled, "workspace", Some(&source_label));
                if !enabled {
                    disabled_skills.push(entry.clone());
                }
                workspace_skills.push(entry);
            }
        }

        // 4. Active effective skill catalog (same resolution order as `SystemPromptBuilder`).
        let active = skill_snapshots(&self.profile_root, &external_configured, &disabled_set, cwd)?;
        let active_items = active
            .into_iter()
            .map(|skill| {
                let managed = skill.id.starts_with("managed:");
                let source = if managed {
                    "installed"
                } else {
                    let path = PathBuf::from(&skill.path);
                    let canon = path.canonicalize().unwrap_or(path);
                    if workspace_canon != managed_canon && canon.starts_with(&workspace_canon) {
                        "workspace"
                    } else {
                        "external"
                    }
                };
                skill_entry_json(&skill, managed, true, source, None)
            })
            .collect::<Vec<_>>();

        disabled_names.sort();
        Ok(json!({
            "skills": active_items,
            "disabled": disabled_names,
            "disabledSkills": disabled_skills,
            "installed": installed,
            "externalGroups": external_groups,
            "workspaceSkills": workspace_skills,
        }))
    }

    /// Expose SKILL.md content for any skill discovered in managed, external, or workspace roots
    /// (both enabled and disabled).
    fn skill_get(&self, params: Value) -> Result<Value> {
        let requested_id = params.get("id").and_then(Value::as_str);
        let requested_path = params.get("path").and_then(Value::as_str);
        let requested_name = params
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let listed = self.skill_list()?;
        let mut candidates = Vec::new();
        for key in ["installed", "workspaceSkills", "skills", "disabledSkills"] {
            if let Some(items) = listed[key].as_array() {
                candidates.extend(items.iter());
            }
        }
        if let Some(groups) = listed["externalGroups"].as_array() {
            for group in groups {
                if let Some(items) = group["skills"].as_array() {
                    candidates.extend(items.iter());
                }
            }
        }
        for skill in candidates {
            let matched = if let Some(id) = requested_id {
                skill["id"]
                    .as_str()
                    .is_some_and(|cur| normalize_skill_id(cur) == normalize_skill_id(id))
            } else if let Some(path) = requested_path {
                skill["path"].as_str() == Some(path)
            } else {
                skill["name"].as_str() == Some(requested_name)
                    || skill["dirName"].as_str() == Some(requested_name)
            };
            if matched {
                let path = skill["path"].as_str().unwrap_or_default();
                return Ok(json!({
                    "id": skill["id"],
                    "path": path,
                    "content": std::fs::read_to_string(path)?,
                }));
            }
        }
        anyhow::bail!("skill not found")
    }

    async fn skill_set_enabled(self: &Arc<Self>, params: SkillSetParam) -> Result<Value> {
        let target_id = if let Some(id) = params
            .id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            if let Some(dir_name) = id.strip_prefix("managed:") {
                validate_skill_name(dir_name)?;
                managed_skill_id(dir_name)
            } else {
                normalize_skill_id(id)
            }
        } else if let Some(name) = params
            .name
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            validate_skill_name(name)?;
            managed_skill_id(name)
        } else {
            anyhow::bail!("skill.set requires id or name");
        };

        let listed = self.skill_list()?;
        let known = find_skill_by_id(&listed, &target_id);
        let already_disabled = self
            .profile
            .read()
            .config
            .disabled_skills
            .iter()
            .any(|id| normalize_skill_id(id) == normalize_skill_id(&target_id));
        anyhow::ensure!(
            known.is_some() || (params.enabled && already_disabled),
            "skill not found: {target_id}"
        );

        let canonical_id = known
            .and_then(|s| s["id"].as_str().map(ToOwned::to_owned))
            .unwrap_or_else(|| target_id.clone());
        let display_name = known
            .and_then(|s| s["name"].as_str().map(ToOwned::to_owned))
            .or_else(|| params.name.clone())
            .unwrap_or_else(|| canonical_id.clone());
        let norm_target = normalize_skill_id(&canonical_id);

        self.edit_profile(|profile| {
            profile
                .disabled_skills
                .retain(|existing| normalize_skill_id(existing) != norm_target);
            if !params.enabled {
                profile.disabled_skills.push(canonical_id.clone());
                profile.disabled_skills.sort();
                profile.disabled_skills.dedup();
            }
            Ok(())
        })
        .await?;

        Ok(json!({
            "id": canonical_id,
            "name": display_name,
            "enabled": params.enabled,
        }))
    }

    async fn skill_add(self: &Arc<Self>, params: SkillAddParam) -> Result<Value> {
        validate_skill_name(&params.name)?;
        let name = params.name;
        let files = decode_skill_files(params.content, params.files)?;
        let dir = self
            .profile_root
            .join(dwo_agent_service::SKILLS_DIR)
            .join(&name);
        anyhow::ensure!(!dir.exists(), "skill already exists: {name}");
        let result = async {
            for (relative, bytes) in &files {
                self.profile
                    .write_resource(&dir.join(relative), bytes.clone(), |_| Ok(()))
                    .await?;
            }
            let (external, disabled) = {
                let profile = self.profile.read();
                let disabled = profile
                    .config
                    .disabled_skills
                    .iter()
                    .map(|id| normalize_skill_id(id))
                    .collect();
                (profile.config.external_skills_dirs.clone(), disabled)
            };
            skill_snapshots(&self.profile_root, &external, &disabled, &self.profile_root)?;
            Ok::<_, anyhow::Error>(())
        }
        .await;
        if let Err(error) = result {
            let _ = self.profile.remove_resource_dir(&dir).await;
            return Err(error);
        }
        // Clear any stale disabled entry for this managed skill name.
        let id = managed_skill_id(&name);
        let norm = normalize_skill_id(&id);
        let had_stale_disable = self
            .profile
            .read()
            .config
            .disabled_skills
            .iter()
            .any(|existing| normalize_skill_id(existing) == norm);
        if had_stale_disable {
            self.edit_profile(|profile| {
                profile
                    .disabled_skills
                    .retain(|existing| normalize_skill_id(existing) != norm);
                Ok(())
            })
            .await?;
        } else {
            self.events
                .publish(
                    "skill.changed",
                    json!({"action": "add", "name": name, "id": id}),
                )
                .await;
        }
        Ok(json!({
            "id": managed_skill_id(&name),
            "name": name,
            "installed": true,
            "path": dir.join("SKILL.md"),
            "fileCount": files.len(),
        }))
    }

    async fn skill_del(self: &Arc<Self>, name: String) -> Result<Value> {
        validate_skill_name(&name)?;
        let dir = self
            .profile_root
            .join(dwo_agent_service::SKILLS_DIR)
            .join(&name);
        let removed = self.profile.remove_resource_dir(&dir).await?;
        let id = managed_skill_id(&name);
        let norm = normalize_skill_id(&id);
        let was_disabled = self
            .profile
            .read()
            .config
            .disabled_skills
            .iter()
            .any(|existing| normalize_skill_id(existing) == norm);
        if was_disabled {
            self.edit_profile(|profile| {
                profile
                    .disabled_skills
                    .retain(|existing| normalize_skill_id(existing) != norm);
                Ok(())
            })
            .await?;
        } else if removed {
            self.events
                .publish(
                    "skill.changed",
                    json!({"action": "del", "name": name, "id": id}),
                )
                .await;
        }
        Ok(json!({"id": managed_skill_id(&name), "name": name, "removed": removed}))
    }

    async fn skill_ref_add(self: &Arc<Self>, params: SkillRefAddParam) -> Result<Value> {
        let mut raw_paths = params.paths;
        if let Some(single) = params.path {
            raw_paths.push(single);
        }
        let cleaned: Vec<PathBuf> = raw_paths
            .into_iter()
            .map(|p| p.trim().to_string())
            .filter(|p| !p.is_empty())
            .map(PathBuf::from)
            .collect();
        anyhow::ensure!(
            !cleaned.is_empty(),
            "skill.ref.add requires at least one path"
        );

        let mut validated = Vec::with_capacity(cleaned.len());
        for raw in cleaned {
            let resolved = resolve_external_dir(&self.profile_root, &raw);
            anyhow::ensure!(
                resolved.is_dir(),
                "skill reference path is not a directory: {}",
                raw.display()
            );
            let scanned = scan_skill_source(&resolved, false)?;
            anyhow::ensure!(
                !scanned.is_empty(),
                "no SKILL.md found in directory: {}",
                raw.display()
            );
            validated.push((raw, resolved, scanned.len()));
        }

        let mut added = Vec::new();
        self.edit_profile(|profile| {
            let mut existing_canon: HashSet<String> = profile
                .external_skills_dirs
                .iter()
                .map(|dir| {
                    let r = resolve_external_dir(&self.profile_root, dir);
                    normalize_skill_id(&r.to_string_lossy())
                })
                .collect();
            for (raw, resolved, count) in &validated {
                let canon = std::fs::canonicalize(resolved).unwrap_or_else(|_| resolved.clone());
                let key = normalize_skill_id(&canon.to_string_lossy());
                if existing_canon.insert(key) {
                    profile.external_skills_dirs.push(raw.clone());
                    added.push(json!({
                        "path": raw.display().to_string(),
                        "skillCount": count,
                    }));
                }
            }
            Ok(())
        })
        .await?;

        Ok(json!({
            "added": added,
            "externalSkillsDirs": self.profile.read().config.external_skills_dirs,
        }))
    }

    async fn skill_ref_del(self: &Arc<Self>, path: String) -> Result<Value> {
        let trimmed = path.trim();
        anyhow::ensure!(!trimmed.is_empty(), "skill.ref.del requires path");
        let target_norm = normalize_skill_id(trimmed);
        let target_resolved_norm = normalize_skill_id(
            &resolve_external_dir(&self.profile_root, Path::new(trimmed)).to_string_lossy(),
        );
        let mut removed = false;
        self.edit_profile(|profile| {
            let before = profile.external_skills_dirs.len();
            profile.external_skills_dirs.retain(|existing| {
                let raw_norm = normalize_skill_id(&existing.to_string_lossy());
                let resolved_norm = normalize_skill_id(
                    &resolve_external_dir(&self.profile_root, existing).to_string_lossy(),
                );
                raw_norm != target_norm && resolved_norm != target_resolved_norm
            });
            removed = profile.external_skills_dirs.len() != before;
            Ok(())
        })
        .await?;

        Ok(json!({
            "path": trimmed,
            "removed": removed,
            "externalSkillsDirs": self.profile.read().config.external_skills_dirs,
        }))
    }
}

fn find_skill_by_id<'a>(listed: &'a Value, id: &str) -> Option<&'a Value> {
    let target = normalize_skill_id(id);
    for key in ["installed", "workspaceSkills"] {
        if let Some(items) = listed[key].as_array()
            && let Some(found) = items.iter().find(|item| {
                item["id"]
                    .as_str()
                    .is_some_and(|cur| normalize_skill_id(cur) == target)
            })
        {
            return Some(found);
        }
    }
    if let Some(groups) = listed["externalGroups"].as_array() {
        for group in groups {
            if let Some(items) = group["skills"].as_array()
                && let Some(found) = items.iter().find(|item| {
                    item["id"]
                        .as_str()
                        .is_some_and(|cur| normalize_skill_id(cur) == target)
                })
            {
                return Some(found);
            }
        }
    }
    None
}

fn skill_entry_json(
    skill: &SkillSnapshot,
    managed: bool,
    enabled: bool,
    source: &str,
    source_root: Option<&str>,
) -> Value {
    let dir_name = skill
        .id
        .strip_prefix("managed:")
        .map(ToOwned::to_owned)
        .or_else(|| {
            skill
                .path
                .parent()
                .and_then(|parent| parent.file_name())
                .map(|name| name.to_string_lossy().into_owned())
        })
        .unwrap_or_else(|| skill.name.clone());
    let mut obj = json!({
        "id": skill.id,
        "name": skill.name,
        "dirName": dir_name,
        "description": skill.description,
        "path": skill.path,
        "fingerprint": skill.fingerprint,
        "managed": managed,
        "enabled": enabled,
        "source": source,
    });
    if let Some(root) = source_root
        && let Some(map) = obj.as_object_mut()
    {
        map.insert("sourceRoot".to_string(), Value::String(root.to_string()));
    }
    obj
}

fn resolve_external_dir(profile_root: &Path, dir: &Path) -> PathBuf {
    let raw = dir.to_string_lossy();
    if let Some(rest) = raw.strip_prefix("~/").or_else(|| raw.strip_prefix("~\\"))
        && let Some(home) = user_home_dir()
    {
        return home.join(rest);
    }
    if dir.is_absolute() {
        dir.to_path_buf()
    } else {
        profile_root.join(dir)
    }
}

fn user_home_dir() -> Option<PathBuf> {
    let key = if cfg!(windows) { "USERPROFILE" } else { "HOME" };
    std::env::var_os(key).map(PathBuf::from)
}

fn validate_skill_name(name: &str) -> Result<()> {
    super::validate_resource_name(name)?;
    anyhow::ensure!(
        !name
            .trim_end_matches([' ', '.'])
            .eq_ignore_ascii_case(".disabled"),
        "reserved skill directory name: {name}"
    );
    Ok(())
}

pub(super) fn skill_snapshots(
    profile_root: &Path,
    external_dirs: &[PathBuf],
    disabled_skills: &HashSet<String>,
    cwd: &Path,
) -> Result<Vec<SkillSnapshot>, PromptBuildError> {
    let external_dirs = external_dirs
        .iter()
        .map(|dir| resolve_external_dir(profile_root, dir))
        .collect();
    SystemPromptBuilder::new(profile_root.to_path_buf(), cwd.to_path_buf())
        .with_external_skill_dirs(Arc::new(RwLock::new(external_dirs)))
        .with_disabled_skills(Arc::new(RwLock::new(disabled_skills.clone())))
        .scan_skills()
}

fn decode_skill_files(
    content: Option<String>,
    files: Option<Vec<SkillFileParam>>,
) -> Result<Vec<(PathBuf, Vec<u8>)>> {
    let has_content = content.is_some();
    let has_files = files.as_ref().is_some_and(|files| !files.is_empty());
    anyhow::ensure!(
        has_content ^ has_files,
        "skill add requires exactly one of content or files"
    );
    if let Some(content) = content {
        return Ok(vec![(PathBuf::from("SKILL.md"), content.into_bytes())]);
    }

    let mut paths = BTreeSet::new();
    let mut decoded = Vec::new();
    for file in files.unwrap_or_default() {
        let path = parse_skill_relative_path(&file.path)?;
        anyhow::ensure!(
            paths.insert(path.clone()),
            "skill add contains duplicate file: {}",
            file.path
        );
        let bytes = STANDARD
            .decode(file.content_base64.as_bytes())
            .map_err(|error| anyhow::anyhow!("decode skill file {}: {error}", file.path))?;
        decoded.push((path, bytes));
    }
    anyhow::ensure!(
        paths.contains(&PathBuf::from("SKILL.md")),
        "skill directory must contain SKILL.md"
    );
    Ok(decoded)
}

fn parse_skill_relative_path(value: &str) -> Result<PathBuf> {
    anyhow::ensure!(!value.is_empty(), "skill file path must not be empty");
    let mut path = PathBuf::new();
    for component in value.split('/') {
        anyhow::ensure!(
            !component.is_empty()
                && component != "."
                && component != ".."
                && !component.contains('\\')
                && !component.contains(':'),
            "skill file path must be a relative slash-separated path: {value}"
        );
        path.push(component);
    }
    Ok(path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn installs_a_skill_file_tree_without_losing_binary_resources() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let asset = [0_u8, 1, 2, 255];
        let result = host
            .handle_method(
                "skill.add",
                json!({
                    "name": "deploy",
                    "files": [
                        {
                            "path": "SKILL.md",
                            "contentBase64": STANDARD.encode("---\nname: deploy\ndescription: Deploy safely\n---\nDeploy it."),
                        },
                        {
                            "path": "references/checklist.md",
                            "contentBase64": STANDARD.encode("Check the deployment."),
                        },
                        {
                            "path": "assets/icon.bin",
                            "contentBase64": STANDARD.encode(asset),
                        }
                    ]
                }),
            )
            .await
            .unwrap();
        assert_eq!(result["installed"], true);
        assert_eq!(result["fileCount"], 3);
        let directory = root.path().join(".agents/skills/deploy");
        assert_eq!(
            std::fs::read(directory.join("assets/icon.bin")).unwrap(),
            asset
        );
        let skills = host.handle_method("skill.list", json!({})).await.unwrap();
        assert_eq!(skills["skills"][0]["name"], "deploy");
        assert_eq!(skills["installed"][0]["id"], "managed:deploy");
        host.shutdown().await;
    }

    #[tokio::test]
    async fn toggling_managed_and_external_skills_filters_context_without_moving_files() {
        let root = tempfile::tempdir().unwrap();
        let ext_single = tempfile::tempdir().unwrap();
        let ext_multi = tempfile::tempdir().unwrap();
        std::fs::write(
            ext_single.path().join("SKILL.md"),
            "---\nname: solo\ndescription: Single external skill\n---\nSolo body",
        )
        .unwrap();
        std::fs::create_dir_all(ext_multi.path().join("pack-a")).unwrap();
        std::fs::write(
            ext_multi.path().join("pack-a/SKILL.md"),
            "---\nname: pack-a\ndescription: Pack skill A\n---\nPack body",
        )
        .unwrap();

        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        host.handle_method(
            "skill.add",
            json!({
                "name": "demo", "content": "---\nname: demo\n---\nRun the CLI."
            }),
        )
        .await
        .unwrap();
        host.handle_method(
            "skill.ref.add",
            json!({
                "paths": [
                    ext_single.path().display().to_string(),
                    ext_multi.path().display().to_string(),
                ]
            }),
        )
        .await
        .unwrap();

        // Disable managed skill by legacy `name` — file stays in `.agents/skills/demo`!
        host.handle_method("skill.set", json!({"name": "demo", "enabled": false}))
            .await
            .unwrap();
        assert!(root.path().join(".agents/skills/demo/SKILL.md").is_file());
        assert!(!root.path().join(".agents/skills/.disabled").exists());

        let listed = host.skill_list().unwrap();
        assert_eq!(listed["disabled"], json!(["demo"]));
        assert_eq!(listed["installed"][0]["enabled"], false);
        assert_eq!(listed["externalGroups"].as_array().unwrap().len(), 2);

        // Disable one external skill by its stable `id` without touching external folder!
        let solo_id = listed["externalGroups"][0]["skills"][0]["id"]
            .as_str()
            .unwrap()
            .to_string();
        host.handle_method("skill.set", json!({"id": solo_id, "enabled": false}))
            .await
            .unwrap();
        assert!(ext_single.path().join("SKILL.md").is_file());

        let listed_after = host.skill_list().unwrap();
        let active_names: Vec<&str> = listed_after["skills"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|s| s["name"].as_str())
            .collect();
        assert_eq!(active_names, vec!["pack-a"]);

        // Re-enable managed skill & delete it; remove external ref.
        host.handle_method("skill.set", json!({"name": "demo", "enabled": true}))
            .await
            .unwrap();
        assert_eq!(host.skill_list().unwrap()["installed"][0]["enabled"], true);

        host.handle_method("skill.del", json!({"name": "demo"}))
            .await
            .unwrap();
        assert!(!root.path().join(".agents/skills/demo").exists());

        host.handle_method(
            "skill.ref.del",
            json!({"path": ext_single.path().display().to_string()}),
        )
        .await
        .unwrap();
        assert_eq!(
            host.skill_list().unwrap()["externalGroups"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        host.shutdown().await;
    }

    #[test]
    fn rejects_skill_file_paths_that_escape_the_skill_directory() {
        assert!(parse_skill_relative_path("../SKILL.md").is_err());
        assert!(parse_skill_relative_path("references\\escape.md").is_err());
        assert!(parse_skill_relative_path("C:/SKILL.md").is_err());
        assert_eq!(
            parse_skill_relative_path("references/checklist.md").unwrap(),
            PathBuf::from("references").join("checklist.md")
        );
    }
}
