use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::Mutex as StdMutex;
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Result, bail};
use serde::Serialize;
use tokio::sync::Mutex;

use super::{PatchChange, PatchFailure, apply_patch, mutation_targets};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileFingerprint {
    len: u64,
    hash_a: u64,
    hash_b: u64,
}

#[derive(Debug, Clone)]
struct LastWriter {
    session_id: String,
    title: String,
    at_ms: u64,
}

const MAX_TRACKED_SEEN: usize = 1024;
const MAX_TRACKED_LAST_WRITERS: usize = 1024;
const MAX_TRACKED_SESSIONS: usize = 512;

#[derive(Default)]
struct FileConflictTracker {
    session_started_ms: HashMap<String, u64>,
    seen: HashMap<(String, PathBuf), FileFingerprint>,
    seen_order: VecDeque<(String, PathBuf)>,
    last_writers: HashMap<PathBuf, LastWriter>,
    last_writers_order: VecDeque<PathBuf>,
}

impl FileConflictTracker {
    fn ensure_session_started(&mut self, session_id: &str, at_ms: u64) -> u64 {
        if let Some(&started) = self.session_started_ms.get(session_id) {
            return started;
        }
        if self.session_started_ms.len() >= MAX_TRACKED_SESSIONS
            && let Some(oldest_key) = self
                .session_started_ms
                .iter()
                .min_by_key(|(_, started)| **started)
                .map(|(id, _)| id.clone())
        {
            self.session_started_ms.remove(&oldest_key);
        }
        self.session_started_ms
            .insert(session_id.to_string(), at_ms);
        at_ms
    }

    fn insert_seen(&mut self, key: (String, PathBuf), fingerprint: FileFingerprint) {
        if let Some(existing) = self.seen.get_mut(&key) {
            *existing = fingerprint;
            return;
        }
        while self.seen.len() >= MAX_TRACKED_SEEN {
            let Some(oldest) = self.seen_order.pop_front() else {
                self.seen.clear();
                break;
            };
            self.seen.remove(&oldest);
        }
        self.seen_order.push_back(key.clone());
        self.seen.insert(key, fingerprint);
    }

    fn insert_last_writer(&mut self, path: PathBuf, writer: LastWriter) {
        if let Some(existing) = self.last_writers.get_mut(&path) {
            *existing = writer;
            return;
        }
        while self.last_writers.len() >= MAX_TRACKED_LAST_WRITERS {
            let Some(oldest) = self.last_writers_order.pop_front() else {
                self.last_writers.clear();
                break;
            };
            self.last_writers.remove(&oldest);
        }
        self.last_writers_order.push_back(path.clone());
        self.last_writers.insert(path, writer);
    }
}

/// Global FIFO shared by every loaded session.
pub struct FileEditManager {
    operation: Mutex<()>,
    tracker: StdMutex<FileConflictTracker>,
}

impl FileEditManager {
    pub fn new() -> Self {
        Self {
            operation: Mutex::new(()),
            tracker: StdMutex::new(FileConflictTracker::default()),
        }
    }

    pub fn record_read(&self, session_id: &str, path: &Path) {
        let normalized = normalize_path(path);
        let Ok(fingerprint) = compute_fingerprint(&normalized) else {
            return;
        };
        let mut tracker = self
            .tracker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        tracker.ensure_session_started(session_id, now_ms());
        tracker.insert_seen((session_id.to_string(), normalized), fingerprint);
    }

    pub async fn execute_for_session(
        &self,
        patch: String,
        cwd: PathBuf,
        session_id: Option<&str>,
        session_title: Option<&str>,
    ) -> Result<FileEditResult> {
        let _operation = self.operation.lock().await;
        if let Some(sid) = session_id {
            let targets = mutation_targets(&patch, &cwd)?;
            let mut checked = HashSet::new();
            for target in targets {
                let norm = normalize_path(&target);
                if !checked.insert(norm.clone()) {
                    continue;
                }
                self.check_stale(sid, &norm, &cwd)?;
            }
        }

        let cwd_for_patch = cwd.clone();
        let applied =
            tokio::task::spawn_blocking(move || apply_patch(&patch, &cwd_for_patch)).await??;

        if let Some(sid) = session_id {
            let title = session_title
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .unwrap_or(sid)
                .to_string();
            self.record_changes(sid, &title, &applied.changes);
        }

        Ok(FileEditResult {
            changes: applied.changes,
            patch: applied.git_patch,
            failure: applied.failure,
            skipped: applied.skipped,
        })
    }

    fn check_stale(&self, session_id: &str, path: &Path, cwd: &Path) -> Result<()> {
        let (started_ms, seen_fp, last_writer) = {
            let mut tracker = self
                .tracker
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let started = tracker.ensure_session_started(session_id, now_ms());
            let seen = tracker
                .seen
                .get(&(session_id.to_string(), path.to_path_buf()))
                .copied();
            let writer = tracker.last_writers.get(path).cloned();
            (started, seen, writer)
        };

        let display = relative_path(path, cwd);
        if let Some(prev_fp) = seen_fp {
            if let Ok(current_fp) = compute_fingerprint(path)
                && current_fp != prev_fp
            {
                let who = match last_writer {
                    Some(writer) if writer.session_id != session_id => format!(
                        "by sibling session {} (\"{}\")",
                        writer.session_id, writer.title
                    ),
                    _ => "externally".to_string(),
                };
                bail!(
                    "Stale file edit rejected: {display} was modified {who} since your last read. Call read_file on {display} first to merge the latest content before editing."
                );
            }
        } else if let Some(writer) = last_writer
            && writer.session_id != session_id
            && writer.at_ms >= started_ms
        {
            bail!(
                "Stale file edit rejected: {display} was modified by sibling session {} (\"{}\"). Call read_file on {display} first to inspect and merge the latest content before editing.",
                writer.session_id,
                writer.title
            );
        }
        Ok(())
    }

    fn record_changes(&self, session_id: &str, title: &str, changes: &[PatchChange]) {
        if changes.is_empty() {
            return;
        }
        let at_ms = now_ms();
        let mut tracker = self
            .tracker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        tracker.ensure_session_started(session_id, at_ms);
        for change in changes {
            let source = normalize_path(&change.path);
            let writer = LastWriter {
                session_id: session_id.to_string(),
                title: title.to_string(),
                at_ms,
            };
            if let Some(moved_to) = &change.moved_to {
                let destination = normalize_path(moved_to);
                tracker
                    .seen
                    .remove(&(session_id.to_string(), source.clone()));
                tracker.insert_last_writer(source, writer.clone());
                if let Ok(fp) = compute_fingerprint(&destination) {
                    tracker.insert_seen((session_id.to_string(), destination.clone()), fp);
                }
                tracker.insert_last_writer(destination, writer);
            } else if change.kind == "delete" {
                tracker
                    .seen
                    .remove(&(session_id.to_string(), source.clone()));
                tracker.insert_last_writer(source, writer);
            } else {
                if let Ok(fp) = compute_fingerprint(&source) {
                    tracker.insert_seen((session_id.to_string(), source.clone()), fp);
                }
                tracker.insert_last_writer(source, writer);
            }
        }
    }
}

impl Default for FileEditManager {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct FileEditResult {
    pub changes: Vec<PatchChange>,
    pub patch: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub failure: Option<PatchFailure>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub skipped: Vec<String>,
}

impl FileEditResult {
    pub fn model_text(&self, cwd: &Path) -> String {
        let applied = self.changes.len();
        let mut text = String::new();
        match &self.failure {
            None => {
                text.push_str("Applied patch:");
                for change in &self.changes {
                    text.push_str(&format!("\n- {}", change_line(change, cwd)));
                }
            }
            Some(failure) => {
                if applied == 0 {
                    text.push_str("Patch failed, no changes were applied.");
                } else {
                    let total = applied + 1 + self.skipped.len();
                    text.push_str(&format!("Applied {applied} of {total} operations:"));
                    for change in &self.changes {
                        text.push_str(&format!("\n- {}", change_line(change, cwd)));
                    }
                }
                text.push_str(&format!(
                    "\nFailed step {} ({}): {}",
                    failure.step, failure.operation, failure.error
                ));
                if !self.skipped.is_empty() {
                    text.push_str("\nSkipped:");
                    for label in &self.skipped {
                        text.push_str(&format!("\n- {label}"));
                    }
                }
                text.push_str(
                    "\nFix the failed step and send the remaining operations in a new patch.",
                );
            }
        }
        text
    }
}

fn normalize_path(path: &Path) -> PathBuf {
    dunce::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn compute_fingerprint(path: &Path) -> std::io::Result<FileFingerprint> {
    let bytes = std::fs::read(path)?;
    let mut hash_a: u64 = 0xcbf29ce484222325;
    let mut hash_b: u64 = 0x84222325cbf29ce4;
    for &byte in &bytes {
        hash_a ^= u64::from(byte);
        hash_a = hash_a.wrapping_mul(0x100000001b3);
        hash_b = hash_b.wrapping_mul(0x100000001b3);
        hash_b ^= u64::from(byte).wrapping_add(0x9e);
    }
    Ok(FileFingerprint {
        len: bytes.len() as u64,
        hash_a,
        hash_b,
    })
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

fn change_line(change: &PatchChange, cwd: &Path) -> String {
    let path = relative_path(&change.path, cwd);
    match &change.moved_to {
        Some(target) => format!("move: {path} -> {}", relative_path(target, cwd)),
        None => format!("{}: {path}", change.kind),
    }
}

fn relative_path(path: &Path, cwd: &Path) -> String {
    path.strip_prefix(cwd).unwrap_or(path).display().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn change(path: &str, kind: &'static str) -> PatchChange {
        PatchChange {
            path: Path::new("C:/work").join(path),
            kind,
            moved_to: None,
            added_lines: None,
            removed_lines: None,
        }
    }

    #[test]
    fn model_text_reports_applied_failed_and_skipped_steps() {
        let cwd = Path::new("C:/work");
        let applied = FileEditResult {
            changes: vec![change("a.txt", "add")],
            patch: String::new(),
            failure: None,
            skipped: Vec::new(),
        };
        assert_eq!(applied.model_text(cwd), "Applied patch:\n- add: a.txt");

        let partial = FileEditResult {
            changes: vec![change("a.txt", "add")],
            patch: String::new(),
            failure: Some(PatchFailure {
                step: 2,
                operation: "Update File: missing.txt".to_string(),
                error: "Failed to read file to update missing.txt".to_string(),
            }),
            skipped: vec!["Delete File: keep.txt".to_string()],
        };
        let text = partial.model_text(cwd);
        assert!(text.starts_with("Applied 1 of 3 operations:\n- add: a.txt"));
        assert!(text.contains("Failed step 2 (Update File: missing.txt): Failed to read"));
        assert!(text.contains("Skipped:\n- Delete File: keep.txt"));
        assert!(text.contains("Fix the failed step"));
    }

    #[tokio::test]
    async fn stale_read_guard_rejects_sibling_overwrite_until_reread() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("shared.rs");
        std::fs::write(&file, "fn a() {}\nfn b() {}\n").unwrap();
        let manager = FileEditManager::new();

        // Both sessions read initial version.
        manager.record_read("session-a", &file);
        manager.record_read("session-b", &file);

        // Session B edits fn b().
        let patch_b = "*** Begin Patch\n*** Update File: shared.rs\n@@\n fn a() {}\n-fn b() {}\n+fn b() { /* b */ }\n*** End Patch";
        let res_b = manager
            .execute_for_session(
                patch_b.to_string(),
                dir.path().to_path_buf(),
                Some("session-b"),
                Some("Backend work"),
            )
            .await
            .unwrap();
        assert!(res_b.failure.is_none());

        // Session A attempts to edit based on stale read -> rejected with sibling info.
        let patch_a = "*** Begin Patch\n*** Update File: shared.rs\n@@\n-fn a() {}\n+fn a() { /* a */ }\n*** End Patch";
        let err = manager
            .execute_for_session(
                patch_a.to_string(),
                dir.path().to_path_buf(),
                Some("session-a"),
                Some("Frontend work"),
            )
            .await
            .unwrap_err();
        let msg = err.to_string();
        assert!(msg.contains("session-b"), "{msg}");
        assert!(msg.contains("Backend work"), "{msg}");
        assert!(msg.contains("read_file"), "{msg}");

        // After re-reading, session A succeeds immediately (no lock/lease blocking).
        manager.record_read("session-a", &file);
        let res_a = manager
            .execute_for_session(
                patch_a.to_string(),
                dir.path().to_path_buf(),
                Some("session-a"),
                Some("Frontend work"),
            )
            .await
            .unwrap();
        assert!(res_a.failure.is_none());
        let content = std::fs::read_to_string(&file).unwrap();
        assert!(content.contains("/* a */"));
        assert!(content.contains("/* b */"));
    }
}
