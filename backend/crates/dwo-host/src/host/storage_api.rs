use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::Host;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageSummary {
    profile_root: String,
    total_bytes: u64,
    /// `sessions[].dbBytes` is zero when false; call `storage.session.list` for the
    /// per-session document/chunk breakdown.
    session_sizes_included: bool,
    categories: StorageCategories,
    database: StorageDatabaseInfo,
    sessions: Vec<StorageSessionItem>,
    workspaces: Vec<StorageWorkspaceItem>,
    skills: Vec<StorageSkillItem>,
    logs: StorageLogsInfo,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageCategories {
    sessions_bytes: u64,
    workspaces_bytes: u64,
    attachments_bytes: u64,
    skills_bytes: u64,
    logs_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageDatabaseInfo {
    bytes: u64,
    freelist_bytes: u64,
    page_size: u64,
    page_count: u64,
    freelist_count: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageSessionItem {
    session_id: String,
    title: String,
    archived: bool,
    updated_at_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    project_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    project_name: Option<String>,
    db_bytes: u64,
    workspace_bytes: u64,
    total_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageWorkspaceItem {
    name: String,
    path: String,
    bytes: u64,
    orphan: bool,
    owner_kind: &'static str,
    owner_title: Option<String>,
    archived: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageSkillItem {
    name: String,
    bytes: u64,
    disabled: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StorageLogsInfo {
    bytes: u64,
    file_count: usize,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CleanWorkspacesParam {
    #[serde(default)]
    names: Vec<String>,
    #[serde(default)]
    orphans_only: bool,
}

impl Host {
    pub(crate) async fn dispatch_storage(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let action = method.strip_prefix("storage.").unwrap_or_default();
        match action {
            "get" => self.storage_summary().await,
            "session.list" => self.storage_sessions().await,
            "vacuum" => self.storage_vacuum().await,
            "workspace.del" => {
                let params: CleanWorkspacesParam = serde_json::from_value(params)?;
                self.storage_clean_workspaces(params).await
            }
            "log.del" => self.storage_clean_logs().await,
            "open" => self.storage_open_profile_dir().await,
            _ => anyhow::bail!("unknown storage action: {action}"),
        }
    }

    async fn storage_summary(&self) -> Result<Value> {
        let profile_root_fs = self.profile_root.clone();
        let fs_task = tokio::task::spawn_blocking(move || {
            let attachments_bytes = dir_bytes(&profile_root_fs.join("runtime/attachments"));
            let (logs_bytes, log_file_count) = dir_bytes_and_files(&profile_root_fs.join("logs"));
            let (skills, skills_bytes) =
                scan_skills(&profile_root_fs.join(dwo_agent_service::SKILLS_DIR));
            (
                attachments_bytes,
                logs_bytes,
                log_file_count,
                skills,
                skills_bytes,
            )
        });
        let (session_stats, db_stats, fs_res) = tokio::join!(
            self.service.session_storage_headers(),
            self.service.database_storage_stats(),
            fs_task,
        );
        let session_stats = session_stats?;
        let db_stats = db_stats?;
        let (attachments_bytes, logs_bytes, log_file_count, skills, skills_bytes) =
            fs_res.context("join storage filesystem scan task")?;
        let mut session_projects = self.projects.session_project_labels(
            &session_stats
                .iter()
                .map(|s| s.session_id.as_str())
                .collect(),
        );
        let profile_root = self.profile_root.clone();

        let summary = tokio::task::spawn_blocking(move || -> Result<StorageSummary> {
            let session_map: HashMap<String, (String, bool)> = session_stats
                .iter()
                .map(|s| (s.session_id.to_string(), (s.title.clone(), s.archived)))
                .collect();

            let sessions_db_bytes = if db_stats.bytes > 0 {
                db_stats.bytes
            } else {
                sqlite_db_bytes(&profile_root.join(dwo_agent_service::STATE_DB_FILE))
            };
            let (workspaces, workspaces_bytes, ws_by_session) =
                scan_workspaces(&profile_root.join("runtime/workspaces"), &session_map);

            let mut sessions: Vec<StorageSessionItem> = session_stats
                .into_iter()
                .map(|s| {
                    let id = s.session_id.to_string();
                    let ws_bytes = ws_by_session.get(&id).copied().unwrap_or(0);
                    let (project_id, project_name) = session_projects
                        .remove(&id)
                        .map(|(pid, pname)| (Some(pid), Some(pname)))
                        .unwrap_or((None, None));
                    StorageSessionItem {
                        session_id: id,
                        title: s.title,
                        archived: s.archived,
                        updated_at_ms: s.updated_at_ms,
                        project_id,
                        project_name,
                        db_bytes: s.db_bytes,
                        workspace_bytes: ws_bytes,
                        total_bytes: s.db_bytes.saturating_add(ws_bytes),
                    }
                })
                .collect();
            sessions.sort_by(|a, b| {
                b.total_bytes
                    .cmp(&a.total_bytes)
                    .then_with(|| b.updated_at_ms.cmp(&a.updated_at_ms))
            });

            let categories = StorageCategories {
                sessions_bytes: sessions_db_bytes,
                workspaces_bytes,
                attachments_bytes,
                skills_bytes,
                logs_bytes,
            };
            let total_bytes = categories
                .sessions_bytes
                .saturating_add(categories.workspaces_bytes)
                .saturating_add(categories.attachments_bytes)
                .saturating_add(categories.skills_bytes)
                .saturating_add(categories.logs_bytes);

            Ok(StorageSummary {
                profile_root: clean_display_path(&profile_root),
                total_bytes,
                session_sizes_included: false,
                categories,
                database: StorageDatabaseInfo {
                    bytes: sessions_db_bytes,
                    freelist_bytes: db_stats.freelist_bytes,
                    page_size: db_stats.page_size,
                    page_count: db_stats.page_count,
                    freelist_count: db_stats.freelist_count,
                },
                sessions,
                workspaces,
                skills,
                logs: StorageLogsInfo {
                    bytes: logs_bytes,
                    file_count: log_file_count,
                },
            })
        })
        .await
        .context("join storage summary task")??;

        Ok(serde_json::to_value(summary)?)
    }

    /// Per-session byte breakdown. This scans the document/chunk tables, so it
    /// is intentionally a separate query from the fast `storage.summary`.
    async fn storage_sessions(&self) -> Result<Value> {
        let stats = self.service.session_storage_stats().await?;
        Ok(json!({"sessions": stats}))
    }

    async fn storage_vacuum(&self) -> Result<Value> {
        let result = self.service.vacuum_database().await?;
        Ok(serde_json::to_value(result)?)
    }

    async fn storage_clean_workspaces(&self, params: CleanWorkspacesParam) -> Result<Value> {
        let session_stats = self.service.session_storage_headers().await?;
        let projects = self.projects.list();
        let profile_root = self.profile_root.clone();

        let result = tokio::task::spawn_blocking(move || -> Result<Value> {
            let ws_root = profile_root.join("runtime/workspaces");
            if !ws_root.is_dir() {
                return Ok(json!({
                    "removedCount": 0,
                    "reclaimedBytes": 0,
                    "skipped": [],
                }));
            }
            let known_sessions: HashSet<String> = session_stats
                .into_iter()
                .map(|s| s.session_id.to_string())
                .collect();
            let known_projects: HashSet<String> = projects.into_iter().map(|p| p.id).collect();

            let targets: Vec<String> = if params.orphans_only {
                let mut orphans = Vec::new();
                for entry in std::fs::read_dir(&ws_root)? {
                    let entry = entry?;
                    let name = entry.file_name().to_string_lossy().into_owned();
                    if name.starts_with("session-")
                        && !known_sessions.contains(&name)
                        && !known_projects.contains(&name)
                    {
                        orphans.push(name);
                    }
                }
                orphans
            } else {
                params
                    .names
                    .into_iter()
                    .filter(|name| name.starts_with("session-"))
                    .collect()
            };

            let canonical_root = ws_root.canonicalize().unwrap_or_else(|_| ws_root.clone());
            let mut removed_count = 0usize;
            let mut reclaimed_bytes = 0u64;
            let mut skipped = Vec::new();

            for name in targets {
                if !is_safe_single_segment(&name) {
                    skipped.push(json!({"name": name, "reason": "invalid workspace name"}));
                    continue;
                }
                let target = ws_root.join(&name);
                if !target.exists() {
                    continue;
                }
                if let Ok(resolved) = target.canonicalize()
                    && !resolved.starts_with(&canonical_root)
                {
                    skipped.push(json!({"name": name, "reason": "path escapes workspace root"}));
                    continue;
                }
                let bytes = entry_bytes(&target);
                let remove_res = if target.is_dir() {
                    std::fs::remove_dir_all(&target)
                } else {
                    std::fs::remove_file(&target)
                };
                match remove_res {
                    Ok(()) => {
                        removed_count += 1;
                        reclaimed_bytes = reclaimed_bytes.saturating_add(bytes);
                    }
                    Err(error) => {
                        skipped.push(json!({"name": name, "reason": error.to_string()}));
                    }
                }
            }

            Ok(json!({
                "removedCount": removed_count,
                "reclaimedBytes": reclaimed_bytes,
                "skipped": skipped,
            }))
        })
        .await
        .context("join workspace cleanup task")??;

        Ok(result)
    }

    async fn storage_clean_logs(&self) -> Result<Value> {
        let logs_dir = self.profile_root.join("logs");
        let result = tokio::task::spawn_blocking(move || -> Result<Value> {
            if !logs_dir.is_dir() {
                return Ok(json!({
                    "removedFiles": 0,
                    "reclaimedBytes": 0,
                    "skippedFiles": 0,
                }));
            }
            let mut removed_files = 0usize;
            let mut reclaimed_bytes = 0u64;
            let mut skipped_files = 0usize;
            for entry in std::fs::read_dir(&logs_dir)? {
                let entry = entry?;
                let path = entry.path();
                if !path.is_file() {
                    continue;
                }
                let size = std::fs::metadata(&path).map_or(0, |m| m.len());
                match std::fs::remove_file(&path) {
                    Ok(()) => {
                        removed_files += 1;
                        reclaimed_bytes = reclaimed_bytes.saturating_add(size);
                    }
                    Err(_) => {
                        // Active log files held open by the daemon may be locked on Windows;
                        // try truncating them in place, otherwise skip gracefully.
                        match std::fs::OpenOptions::new()
                            .write(true)
                            .truncate(true)
                            .open(&path)
                        {
                            Ok(_) => {
                                removed_files += 1;
                                reclaimed_bytes = reclaimed_bytes.saturating_add(size);
                            }
                            Err(_) => {
                                skipped_files += 1;
                            }
                        }
                    }
                }
            }
            Ok(json!({
                "removedFiles": removed_files,
                "reclaimedBytes": reclaimed_bytes,
                "skippedFiles": skipped_files,
            }))
        })
        .await
        .context("join log cleanup task")??;
        Ok(result)
    }

    async fn storage_open_profile_dir(&self) -> Result<Value> {
        let dir = clean_display_path(&self.profile_root);
        let target = PathBuf::from(&dir);
        tokio::task::spawn_blocking(move || open_in_file_manager(&target))
            .await
            .context("join open profile directory task")??;
        Ok(json!({
            "opened": true,
            "path": dir,
        }))
    }
}

fn clean_display_path(path: &Path) -> String {
    dwo_platform::strip_windows_verbatim(path)
}

fn is_safe_single_segment(name: &str) -> bool {
    !name.is_empty() && name != "." && name != ".." && !name.contains('/') && !name.contains('\\')
}

fn sqlite_db_bytes(db_path: &Path) -> u64 {
    let mut total = std::fs::metadata(db_path).map_or(0, |m| m.len());
    let os = db_path.as_os_str();
    for suffix in ["-wal", "-shm"] {
        let mut sidecar = os.to_os_string();
        sidecar.push(suffix);
        total =
            total.saturating_add(std::fs::metadata(PathBuf::from(sidecar)).map_or(0, |m| m.len()));
    }
    total
}

fn entry_bytes(path: &Path) -> u64 {
    match std::fs::symlink_metadata(path) {
        Ok(meta) if meta.file_type().is_symlink() => 0,
        Ok(meta) if meta.is_file() => meta.len(),
        Ok(meta) if meta.is_dir() => dir_bytes(path),
        _ => 0,
    }
}

fn dir_bytes(root: &Path) -> u64 {
    dir_bytes_and_files(root).0
}

fn dir_bytes_and_files(root: &Path) -> (u64, usize) {
    if !root.is_dir() {
        return (0, 0);
    }
    let mut total = 0u64;
    let mut files = 0usize;
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let Ok(file_type) = entry.file_type() else {
                continue;
            };
            if file_type.is_symlink() {
                continue;
            }
            if file_type.is_dir() {
                stack.push(entry.path());
            } else if file_type.is_file() {
                files += 1;
                if let Ok(meta) = entry.metadata() {
                    total = total.saturating_add(meta.len());
                }
            }
        }
    }
    (total, files)
}

fn scan_skills(skills_root: &Path) -> (Vec<StorageSkillItem>, u64) {
    if !skills_root.is_dir() {
        return (Vec::new(), 0);
    }
    let mut items = Vec::new();
    let mut total = 0u64;
    let Ok(entries) = std::fs::read_dir(skills_root) else {
        return (Vec::new(), 0);
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        let path = entry.path();
        if name == ".disabled" && path.is_dir() {
            if let Ok(disabled_entries) = std::fs::read_dir(&path) {
                for sub in disabled_entries.flatten() {
                    let sub_name = sub.file_name().to_string_lossy().into_owned();
                    let bytes = entry_bytes(&sub.path());
                    total = total.saturating_add(bytes);
                    items.push(StorageSkillItem {
                        name: sub_name,
                        bytes,
                        disabled: true,
                    });
                }
            }
            continue;
        }
        if name.starts_with('.') {
            total = total.saturating_add(entry_bytes(&path));
            continue;
        }
        let bytes = entry_bytes(&path);
        total = total.saturating_add(bytes);
        items.push(StorageSkillItem {
            name,
            bytes,
            disabled: false,
        });
    }
    items.sort_by(|a, b| b.bytes.cmp(&a.bytes).then_with(|| a.name.cmp(&b.name)));
    (items, total)
}

fn scan_workspaces(
    ws_root: &Path,
    sessions: &HashMap<String, (String, bool)>,
) -> (Vec<StorageWorkspaceItem>, u64, HashMap<String, u64>) {
    if !ws_root.is_dir() {
        return (Vec::new(), 0, HashMap::new());
    }
    let mut items = Vec::new();
    let mut total = 0u64;
    let mut by_session = HashMap::new();
    let Ok(entries) = std::fs::read_dir(ws_root) else {
        return (Vec::new(), 0, HashMap::new());
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        let path = entry.path();
        let bytes = entry_bytes(&path);
        total = total.saturating_add(bytes);
        // Only expose session-owned workspaces (`runtime/workspaces/session-*`)
        // as cleanable items so project workspaces are never accidentally deleted.
        if !name.starts_with("session-") {
            continue;
        }
        let (orphan, owner_kind, owner_title, archived) =
            if let Some((title, archived)) = sessions.get(&name) {
                by_session.insert(name.clone(), bytes);
                (false, "session", Some(title.clone()), *archived)
            } else {
                (true, "orphan", None, false)
            };
        items.push(StorageWorkspaceItem {
            name,
            path: clean_display_path(&path),
            bytes,
            orphan,
            owner_kind,
            owner_title,
            archived,
        });
    }
    items.sort_by(|a, b| {
        b.orphan
            .cmp(&a.orphan)
            .then_with(|| b.bytes.cmp(&a.bytes))
            .then_with(|| a.name.cmp(&b.name))
    });
    (items, total, by_session)
}

fn open_in_file_manager(path: &Path) -> Result<()> {
    anyhow::ensure!(
        path.exists(),
        "profile directory does not exist: {}",
        path.display()
    );
    #[cfg(windows)]
    {
        Command::new("explorer.exe")
            .arg(path)
            .spawn()
            .context("launch explorer.exe")?;
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    {
        Command::new("open")
            .arg(path)
            .spawn()
            .context("launch Finder")?;
        return Ok(());
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        Command::new("xdg-open")
            .arg(path)
            .spawn()
            .context("launch xdg-open")?;
        return Ok(());
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use crate::Host;
    use crate::host::HostSessionOptions;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn storage_summary_and_maintenance_rpcs_work_safely() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let active_id = host
            .create_session(HostSessionOptions {
                title: Some("Active Session".to_string()),
                ..Default::default()
            })
            .await
            .unwrap();
        let second_id = host
            .create_session(HostSessionOptions {
                title: Some("Second Session".to_string()),
                ..Default::default()
            })
            .await
            .unwrap();

        // Populate managed session workspace, orphan workspace, non-session dir, attachment, skill, and log.
        let ws_root = root.path().join("runtime/workspaces");
        let active_ws = ws_root.join(active_id.to_string());
        let orphan_ws = ws_root.join("session-orphan-deadbeef");
        let project_ws = ws_root.join("project-keep-me");
        std::fs::create_dir_all(&active_ws).unwrap();
        std::fs::create_dir_all(&orphan_ws).unwrap();
        std::fs::create_dir_all(&project_ws).unwrap();
        std::fs::write(active_ws.join("build.bin"), vec![1u8; 4096]).unwrap();
        std::fs::write(orphan_ws.join("stale.bin"), vec![2u8; 8192]).unwrap();
        std::fs::write(project_ws.join("keep.txt"), b"important").unwrap();

        let att_dir = root.path().join("runtime/attachments");
        std::fs::create_dir_all(&att_dir).unwrap();
        std::fs::write(att_dir.join("img.webp"), vec![3u8; 1024]).unwrap();

        let skill_dir = root.path().join(".agents/skills/demo-skill");
        std::fs::create_dir_all(&skill_dir).unwrap();
        std::fs::write(skill_dir.join("SKILL.md"), vec![4u8; 2048]).unwrap();

        let logs_dir = root.path().join("logs");
        std::fs::create_dir_all(&logs_dir).unwrap();
        std::fs::write(logs_dir.join("old.log"), vec![5u8; 512]).unwrap();

        let summary = host
            .dispatch_storage("storage.get", json!({}))
            .await
            .unwrap();
        assert!(summary["database"]["bytes"].as_u64().unwrap() > 0);
        assert_eq!(summary["sessionSizesIncluded"], false);
        assert!(
            summary["sessions"]
                .as_array()
                .unwrap()
                .iter()
                .all(|session| session["dbBytes"].as_u64() == Some(0)),
            "fast summary must not scan document/chunk sizes"
        );
        let sizes = host
            .dispatch_storage("storage.session.list", json!({}))
            .await
            .unwrap();
        assert!(
            sizes["sessions"]
                .as_array()
                .unwrap()
                .iter()
                .any(|session| session["dbBytes"].as_u64().unwrap_or(0) > 0),
            "storage.session.list must report per-session bytes"
        );
        assert_eq!(
            summary["categories"]["attachmentsBytes"].as_u64().unwrap(),
            1024
        );
        assert_eq!(summary["categories"]["skillsBytes"].as_u64().unwrap(), 2048);
        assert_eq!(summary["categories"]["logsBytes"].as_u64().unwrap(), 512);
        assert_eq!(summary["logs"]["fileCount"].as_u64().unwrap(), 1);

        // Only `session-*` directories are exposed as cleanable workspaces (project dir excluded).
        let workspaces = summary["workspaces"].as_array().unwrap();
        let ws_names: Vec<&str> = workspaces
            .iter()
            .map(|w| w["name"].as_str().unwrap())
            .collect();
        assert!(ws_names.contains(&"session-orphan-deadbeef"));
        assert!(ws_names.contains(&active_id.to_string().as_str()));
        assert!(!ws_names.contains(&"project-keep-me"));
        let orphan_entry = workspaces
            .iter()
            .find(|w| w["name"] == "session-orphan-deadbeef")
            .unwrap();
        assert_eq!(orphan_entry["orphan"], true);

        // Clean orphans only must remove the orphan session dir and keep active + project dirs.
        let clean_orphans = host
            .dispatch_storage("storage.workspace.del", json!({ "orphansOnly": true }))
            .await
            .unwrap();
        assert_eq!(clean_orphans["removedCount"].as_u64().unwrap(), 1);
        assert_eq!(clean_orphans["reclaimedBytes"].as_u64().unwrap(), 8192);
        assert!(!orphan_ws.exists());
        assert!(active_ws.exists());
        assert!(project_ws.exists());

        // Path traversal and non-session targets must be ignored/rejected.
        let traversal = host
            .dispatch_storage(
                "storage.workspace.del",
                json!({ "names": ["../logs", "session-../logs", "project-keep-me"] }),
            )
            .await
            .unwrap();
        assert_eq!(traversal["removedCount"].as_u64().unwrap(), 0);
        assert!(logs_dir.exists());
        assert!(project_ws.exists());

        // Batch archive active sessions via session.set.
        let archived = host
            .handle_method(
                "session.set",
                json!({ "ids": [second_id.to_string(), "not-a-valid-id"], "archived": true }),
            )
            .await
            .unwrap();
        assert_eq!(archived["archivedCount"].as_u64().unwrap(), 1);
        assert_eq!(archived["skipped"].as_array().unwrap().len(), 1);

        // Clean logs removes old.log.
        let clean_logs = host
            .dispatch_storage("storage.log.del", json!({}))
            .await
            .unwrap();
        assert_eq!(clean_logs["removedFiles"].as_u64().unwrap(), 1);
        assert_eq!(clean_logs["reclaimedBytes"].as_u64().unwrap(), 512);
        assert!(!logs_dir.join("old.log").exists());

        // Vacuum runs cleanly and returns stats.
        let vacuum = host
            .dispatch_storage("storage.vacuum", json!({}))
            .await
            .unwrap();
        assert!(vacuum["beforeBytes"].as_u64().unwrap() > 0);
        assert!(vacuum["afterBytes"].as_u64().unwrap() > 0);

        host.shutdown().await;
    }
}
