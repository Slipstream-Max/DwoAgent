use std::collections::VecDeque;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::Result;
use dwo_agent_service::SessionId;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::Host;
use super::attachment_api::{file_uri_from_path, friendly_path};

mod download;

const DEFAULT_LIMIT: usize = 50;
const MAX_LIMIT: usize = 200;
const MAX_DEPTH: usize = 12;
const MAX_SCANNED_ENTRIES: usize = 20_000;
const SEARCH_TIME_BUDGET: Duration = Duration::from_millis(180);

const ALWAYS_IGNORED_DIRS: &[&str] = &[
    ".git",
    "node_modules",
    "target",
    ".dart_tool",
    ".gradle",
    "__pycache__",
    ".venv",
    "venv",
    "Pods",
    ".symlinks",
    ".ephemeral",
    ".next",
    ".nuxt",
    ".cache",
];

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct WorkspaceListParam {
    #[serde(default)]
    session_id: Option<String>,
    #[serde(default)]
    cwd: Option<String>,
    #[serde(default)]
    query: String,
    #[serde(default)]
    limit: Option<usize>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct WorkspacePathEntry {
    name: String,
    relative_path: String,
    path: String,
    uri: String,
    is_dir: bool,
    size: u64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct WorkspaceSearchPathsResponse {
    root: String,
    entries: Vec<WorkspacePathEntry>,
    truncated: bool,
}

#[derive(Debug, Clone)]
struct IgnoreRule {
    base_rel: String,
    pattern: String,
    dir_only: bool,
    anchored: bool,
    negated: bool,
}

#[derive(Debug)]
struct Candidate {
    name: String,
    relative_path: String,
    abs_path: PathBuf,
    is_dir: bool,
    score: (u8, usize, usize, bool, String),
}

impl Host {
    pub(super) async fn dispatch_workspace(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "workspace.read" => self.read_workspace_chunk(params).await,
            "workspace.list" => {
                let params: WorkspaceListParam = serde_json::from_value(params)?;
                let root = self
                    .resolve_workspace_root(params.session_id.as_deref(), params.cwd.as_deref())
                    .await?;
                let Some(root) = root else {
                    return Ok(json!({
                        "root": "",
                        "entries": [],
                        "truncated": false,
                    }));
                };
                let query = params.query;
                let limit = params.limit.unwrap_or(DEFAULT_LIMIT).clamp(1, MAX_LIMIT);
                let response = tokio::task::spawn_blocking(move || {
                    search_workspace_paths(&root, &query, limit)
                })
                .await??;
                Ok(serde_json::to_value(response)?)
            }
            other => anyhow::bail!("unknown workspace RPC method: {other}"),
        }
    }

    async fn resolve_workspace_root(
        &self,
        session_id: Option<&str>,
        cwd: Option<&str>,
    ) -> Result<Option<PathBuf>> {
        if let Some(raw_id) = session_id.map(str::trim).filter(|id| !id.is_empty()) {
            let id = SessionId::parse(raw_id.to_string()).map_err(anyhow::Error::msg)?;
            let status = self.service.status(&id).await?;
            return Ok(Some(status.record.info.cwd));
        }
        if let Some(raw_cwd) = cwd.map(str::trim).filter(|path| !path.is_empty()) {
            return Ok(Some(PathBuf::from(raw_cwd)));
        }
        Ok(None)
    }
}

fn search_workspace_paths(
    root: &Path,
    raw_query: &str,
    limit: usize,
) -> Result<WorkspaceSearchPathsResponse> {
    let canonical = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    let root_display = friendly_path(&canonical);
    if !canonical.is_dir() {
        return Ok(WorkspaceSearchPathsResponse {
            root: root_display,
            entries: Vec::new(),
            truncated: false,
        });
    }

    let normalized_query = normalize_query(raw_query);
    let want_dir = normalized_query.want_dir;
    let query_lower = normalized_query.query_lower;
    let query_chars: Vec<char> = query_lower.chars().collect();
    let empty_query = query_lower.is_empty() && !want_dir;

    let started = Instant::now();
    let mut scanned = 0usize;
    let mut truncated = false;
    let mut matches: Vec<Candidate> = Vec::new();
    let mut queue: VecDeque<(PathBuf, String, usize, Arc<Vec<IgnoreRule>>)> = VecDeque::new();
    queue.push_back((canonical.clone(), String::new(), 0, Arc::new(Vec::new())));

    while let Some((dir_path, rel_prefix, depth, parent_rules)) = queue.pop_front() {
        if scanned >= MAX_SCANNED_ENTRIES || started.elapsed() >= SEARCH_TIME_BUDGET {
            truncated = true;
            break;
        }
        if depth >= MAX_DEPTH {
            continue;
        }

        let rules = load_dir_gitignore(&dir_path, &rel_prefix, &parent_rules);
        let Ok(read_dir) = fs::read_dir(&dir_path) else {
            continue;
        };

        let mut children: Vec<(String, PathBuf, bool, bool)> = Vec::new();
        for entry in read_dir.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.is_empty() {
                continue;
            }
            let Ok(file_type) = entry.file_type() else {
                continue;
            };
            let is_symlink = file_type.is_symlink();
            let abs_path = entry.path();
            let is_dir = if is_symlink {
                fs::metadata(&abs_path).map(|m| m.is_dir()).unwrap_or(false)
            } else {
                file_type.is_dir()
            };
            children.push((name, abs_path, is_dir, is_symlink));
        }

        // Stable order inside each directory: folders first, then case-insensitive name.
        children.sort_by(|a, b| {
            b.2.cmp(&a.2)
                .then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase()))
        });

        for (name, abs_path, is_dir, is_symlink) in children {
            scanned += 1;
            if scanned > MAX_SCANNED_ENTRIES {
                truncated = true;
                break;
            }
            if is_dir && ALWAYS_IGNORED_DIRS.contains(&name.as_str()) {
                continue;
            }
            let relative_path = if rel_prefix.is_empty() {
                name.clone()
            } else {
                format!("{rel_prefix}/{name}")
            };
            if is_ignored(&rules, &relative_path, &name, is_dir) {
                continue;
            }

            if empty_query {
                matches.push(Candidate {
                    name,
                    relative_path: relative_path.clone(),
                    abs_path: abs_path.clone(),
                    is_dir,
                    score: (
                        0,
                        depth + 1,
                        relative_path.len(),
                        !is_dir,
                        relative_path.to_lowercase(),
                    ),
                });
                if matches.len() >= limit {
                    truncated = true;
                    break;
                }
            } else if let Some(score) = score_entry(
                &query_lower,
                &query_chars,
                &name,
                &relative_path,
                is_dir,
                want_dir,
                depth + 1,
            ) {
                matches.push(Candidate {
                    name,
                    relative_path: relative_path.clone(),
                    abs_path: abs_path.clone(),
                    is_dir,
                    score,
                });
            }

            if is_dir && !is_symlink && depth + 1 < MAX_DEPTH {
                queue.push_back((abs_path, relative_path, depth + 1, Arc::clone(&rules)));
            }
        }

        if empty_query && matches.len() >= limit {
            break;
        }
    }

    if !empty_query {
        matches.sort_by(|a, b| a.score.cmp(&b.score));
    }
    if matches.len() > limit {
        matches.truncate(limit);
        truncated = true;
    }

    let entries = matches
        .into_iter()
        .map(|candidate| {
            let mut uri = file_uri_from_path(&candidate.abs_path);
            if candidate.is_dir && !uri.ends_with('/') {
                uri.push('/');
            }
            let size = if candidate.is_dir {
                0
            } else {
                fs::metadata(&candidate.abs_path)
                    .map(|meta| meta.len())
                    .unwrap_or(0)
            };
            WorkspacePathEntry {
                name: candidate.name,
                relative_path: candidate.relative_path,
                path: friendly_path(&candidate.abs_path),
                uri,
                is_dir: candidate.is_dir,
                size,
            }
        })
        .collect();

    Ok(WorkspaceSearchPathsResponse {
        root: root_display,
        entries,
        truncated,
    })
}

struct NormalizedQuery {
    query_lower: String,
    want_dir: bool,
}

fn normalize_query(raw: &str) -> NormalizedQuery {
    let mut cleaned = raw.trim().replace('\\', "/");
    while let Some(stripped) = cleaned.strip_prefix("./") {
        cleaned = stripped.to_string();
    }
    while let Some(stripped) = cleaned.strip_prefix('/') {
        cleaned = stripped.to_string();
    }
    let want_dir = cleaned.ends_with('/');
    let trimmed = cleaned.trim_end_matches('/').to_lowercase();
    NormalizedQuery {
        query_lower: trimmed,
        want_dir,
    }
}

fn score_entry(
    query_lower: &str,
    query_chars: &[char],
    name: &str,
    relative_path: &str,
    is_dir: bool,
    want_dir: bool,
    depth: usize,
) -> Option<(u8, usize, usize, bool, String)> {
    if want_dir && !is_dir {
        return None;
    }
    let rel_lower = relative_path.to_lowercase();
    if query_lower.is_empty() {
        return Some((0, depth, rel_lower.len(), !is_dir, rel_lower));
    }
    let name_lower = name.to_lowercase();

    let tier = if name_lower == query_lower {
        0
    } else if name_lower.starts_with(query_lower) {
        1
    } else if let Some(pos) = name_lower.find(query_lower) {
        if is_word_boundary(&name_lower, pos) {
            2
        } else {
            3
        }
    } else if rel_lower.starts_with(query_lower) {
        4
    } else if rel_lower.contains(query_lower) {
        5
    } else if query_chars.len() <= 64 {
        let penalty = fuzzy_subsequence_penalty(query_chars, &rel_lower)?;
        return Some((6, penalty, rel_lower.len(), !is_dir, rel_lower));
    } else {
        return None;
    };

    Some((tier, depth, rel_lower.len(), !is_dir, rel_lower))
}

fn is_word_boundary(text: &str, byte_pos: usize) -> bool {
    if byte_pos == 0 {
        return true;
    }
    text[..byte_pos]
        .chars()
        .next_back()
        .is_some_and(|ch| matches!(ch, '/' | '_' | '-' | '.' | ' '))
}

/// Returns a lower-is-better penalty when all `needle` chars appear in order
/// within `haystack`, favoring consecutive runs and path-segment boundaries.
fn fuzzy_subsequence_penalty(needle: &[char], haystack: &str) -> Option<usize> {
    if needle.is_empty() {
        return Some(0);
    }
    let mut needle_idx = 0usize;
    let mut prev_match_pos: Option<usize> = None;
    let mut prev_char: Option<char> = None;
    let mut penalty = 0usize;

    for (pos, ch) in haystack.chars().enumerate() {
        if ch == needle[needle_idx] {
            if let Some(prev) = prev_match_pos {
                let gap = pos.saturating_sub(prev + 1);
                if gap > 0 {
                    let at_boundary =
                        prev_char.is_some_and(|c| matches!(c, '/' | '_' | '-' | '.' | ' '));
                    penalty += if at_boundary { gap } else { gap * 3 + 4 };
                }
            } else {
                let at_boundary =
                    pos == 0 || prev_char.is_some_and(|c| matches!(c, '/' | '_' | '-' | '.' | ' '));
                penalty += if at_boundary { pos } else { pos + 6 };
            }
            prev_match_pos = Some(pos);
            needle_idx += 1;
            if needle_idx == needle.len() {
                return Some(penalty);
            }
        }
        prev_char = Some(ch);
    }
    None
}

fn load_dir_gitignore(
    dir_path: &Path,
    rel_prefix: &str,
    parent: &Arc<Vec<IgnoreRule>>,
) -> Arc<Vec<IgnoreRule>> {
    let gitignore_path = dir_path.join(".gitignore");
    let Ok(raw) = fs::read_to_string(&gitignore_path) else {
        return Arc::clone(parent);
    };
    let mut rules = (**parent).clone();
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let (negated, rest) = match trimmed.strip_prefix('!') {
            Some(stripped) => (true, stripped),
            None => (false, trimmed),
        };
        if rest.is_empty() {
            continue;
        }
        let dir_only = rest.ends_with('/');
        let without_trailing = rest.trim_end_matches('/');
        if without_trailing.is_empty() {
            continue;
        }
        let anchored = without_trailing.starts_with('/') || without_trailing.contains('/');
        let pattern = without_trailing.trim_start_matches('/').to_string();
        rules.push(IgnoreRule {
            base_rel: rel_prefix.to_string(),
            pattern,
            dir_only,
            anchored,
            negated,
        });
    }
    Arc::new(rules)
}

fn is_ignored(rules: &[IgnoreRule], rel_path: &str, name: &str, is_dir: bool) -> bool {
    let mut ignored = false;
    for rule in rules {
        if rule.dir_only && !is_dir {
            continue;
        }
        let sub_rel = if rule.base_rel.is_empty() {
            rel_path
        } else {
            let Some(rest) = rel_path
                .strip_prefix(&rule.base_rel)
                .and_then(|value| value.strip_prefix('/'))
            else {
                continue;
            };
            rest
        };
        let matched = if rule.anchored {
            glob_match(&rule.pattern, sub_rel)
        } else {
            glob_match(&rule.pattern, name) || glob_match(&rule.pattern, sub_rel)
        };
        if matched {
            ignored = !rule.negated;
        }
    }
    ignored
}

fn glob_match(pattern: &str, text: &str) -> bool {
    let p: Vec<char> = pattern.chars().collect();
    let t: Vec<char> = text.chars().collect();
    glob_match_slice(&p, &t)
}

fn glob_match_slice(pattern: &[char], text: &[char]) -> bool {
    let mut dp = vec![vec![false; text.len() + 1]; pattern.len() + 1];
    dp[0][0] = true;
    for i in 1..=pattern.len() {
        if pattern[i - 1] == '*' {
            dp[i][0] = dp[i - 1][0];
        }
    }
    for i in 1..=pattern.len() {
        let is_double_star = pattern[i - 1] == '*' && i >= 2 && pattern[i - 2] == '*';
        for j in 1..=text.len() {
            match pattern[i - 1] {
                '*' => {
                    if is_double_star {
                        dp[i][j] = dp[i - 1][j] || dp[i][j - 1];
                    } else {
                        dp[i][j] = dp[i - 1][j] || (text[j - 1] != '/' && dp[i][j - 1]);
                    }
                }
                '?' => {
                    dp[i][j] = text[j - 1] != '/' && dp[i - 1][j - 1];
                }
                ch => {
                    dp[i][j] = ch == text[j - 1] && dp[i - 1][j - 1];
                }
            }
        }
    }
    dp[pattern.len()][text.len()]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::HostSessionOptions;
    use crate::host::tests::write_test_profile;

    #[test]
    fn searches_files_and_folders_with_gitignore_and_ranking() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        fs::write(root.join(".gitignore"), "ignored_dir/\n*.log\n").unwrap();
        fs::create_dir_all(root.join(".git/objects")).unwrap();
        fs::create_dir_all(root.join("target/debug")).unwrap();
        fs::create_dir_all(root.join("ignored_dir")).unwrap();
        fs::create_dir_all(root.join("desktop/lib/shell")).unwrap();
        fs::write(root.join("README.md"), "# dwo").unwrap();
        fs::write(root.join("debug.log"), "skip me").unwrap();
        fs::write(root.join("ignored_dir/secret.txt"), "skip").unwrap();
        fs::write(
            root.join("desktop/lib/shell/composer_io.dart"),
            "class ComposerIo {}",
        )
        .unwrap();
        fs::write(
            root.join("desktop/lib/shell/shell_composer.dart"),
            "class ShellComposer {}",
        )
        .unwrap();

        // Empty query returns top-level entries first and skips ignored dirs/files.
        let top = search_workspace_paths(root, "", 50).unwrap();
        let rels: Vec<&str> = top
            .entries
            .iter()
            .map(|e| e.relative_path.as_str())
            .collect();
        assert!(rels.contains(&"desktop"));
        assert!(rels.contains(&"README.md"));
        assert!(!rels.iter().any(|r| *r == ".git" || r.starts_with(".git/")));
        assert!(!rels.iter().any(|r| r.contains("target")));
        assert!(!rels.iter().any(|r| r.contains("ignored_dir")));
        assert!(!rels.iter().any(|r| r.ends_with(".log")));

        let desktop_entry = top
            .entries
            .iter()
            .find(|e| e.relative_path == "desktop")
            .unwrap();
        assert!(desktop_entry.is_dir);
        assert!(desktop_entry.uri.ends_with('/'));

        // Exact / prefix / path / fuzzy ranking.
        let by_name = search_workspace_paths(root, "composer_io", 10).unwrap();
        assert_eq!(
            by_name.entries.first().unwrap().relative_path,
            "desktop/lib/shell/composer_io.dart"
        );
        assert!(!by_name.entries.first().unwrap().uri.ends_with('/'));
        assert!(by_name.entries.first().unwrap().size > 0);

        let by_path = search_workspace_paths(root, "shell/shell", 10).unwrap();
        assert_eq!(
            by_path.entries.first().unwrap().relative_path,
            "desktop/lib/shell/shell_composer.dart"
        );

        let dirs_only = search_workspace_paths(root, "shell/", 10).unwrap();
        assert_eq!(dirs_only.entries.len(), 1);
        assert_eq!(dirs_only.entries[0].relative_path, "desktop/lib/shell");
        assert!(dirs_only.entries[0].is_dir);
    }

    #[tokio::test]
    async fn workspace_search_paths_rpc_resolves_session_cwd() {
        let root = tempfile::tempdir().unwrap();
        let config = write_test_profile(root.path());

        let project = root.path().join("workspace");
        fs::create_dir_all(project.join("src")).unwrap();
        fs::write(project.join("src/main.rs"), "fn main() {}").unwrap();

        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let session_id = host
            .create_session(HostSessionOptions {
                cwd: Some(project),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();

        let response = host
            .handle_request(
                "desktop",
                "req-1",
                "workspace.list",
                json!({
                    "sessionId": session_id.as_str(),
                    "query": "main.rs",
                }),
            )
            .await
            .unwrap();
        let entries = response["entries"].as_array().unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0]["relativePath"], "src/main.rs");
        assert_eq!(entries[0]["isDir"], false);

        host.shutdown().await;
    }
}
