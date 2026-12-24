mod parser;
mod seek_sequence;

use std::fs;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use serde::Serialize;

use crate::text_encoding::decode_text;

use parser::{Hunk, UpdateChunk, parse_patch};
use seek_sequence::seek_sequence;

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct PatchChange {
    pub path: PathBuf,
    pub kind: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub moved_to: Option<PathBuf>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub added_lines: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub removed_lines: Option<u32>,
}

#[derive(Debug)]
pub struct PatchApplication {
    pub changes: Vec<PatchChange>,
    pub git_patch: String,
    pub failure: Option<PatchFailure>,
    pub skipped: Vec<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct PatchFailure {
    pub step: usize,
    pub operation: String,
    pub error: String,
}

struct AppliedTextChange {
    source: PathBuf,
    destination: PathBuf,
    old: Vec<u8>,
    new: Vec<u8>,
}

pub fn mutation_targets(patch: &str, cwd: &Path) -> Result<Vec<PathBuf>> {
    let hunks = parse_patch(patch)?;
    let mut targets = Vec::new();
    for hunk in hunks {
        match hunk {
            Hunk::Add { .. } => {}
            Hunk::Delete { path } | Hunk::Update { path, .. } | Hunk::Replace { path, .. } => {
                targets.push(resolve_path(cwd, &path));
            }
        }
    }
    Ok(targets)
}

/// OpenAI Codex apply-patch semantics behind dwoagent's local file_edit surface.
/// The CLI, shell interception, streaming input, sandbox adapters, and remote
/// filesystem transport intentionally remain outside this module.
pub fn apply_patch(patch: &str, cwd: &Path) -> Result<PatchApplication> {
    let hunks = parse_patch(patch)?;
    if hunks.is_empty() {
        bail!("No files were modified.");
    }

    let mut changes = Vec::with_capacity(hunks.len());
    let mut git_patch = String::new();
    let labels = hunks.iter().map(hunk_label).collect::<Vec<_>>();
    let mut failure = None;
    let mut skipped = Vec::new();

    for (index, hunk) in hunks.into_iter().enumerate() {
        match apply_hunk(hunk, cwd) {
            Ok((text_change, mut change)) => {
                let (rendered, added, removed) = render_git_patch(&text_change);
                git_patch.push_str(&rendered);
                change.added_lines = added;
                change.removed_lines = removed;
                changes.push(change);
            }
            Err(error) => {
                failure = Some(PatchFailure {
                    step: index + 1,
                    operation: labels[index].clone(),
                    error: format!("{error:#}"),
                });
                skipped = labels[index + 1..].to_vec();
                break;
            }
        }
    }

    Ok(PatchApplication {
        changes,
        git_patch,
        failure,
        skipped,
    })
}

fn apply_hunk(hunk: Hunk, cwd: &Path) -> Result<(AppliedTextChange, PatchChange)> {
    match hunk {
        Hunk::Add { path, contents } => {
            let path = resolve_path(cwd, &path);
            let old_bytes = fs::read(&path).unwrap_or_default();
            let old = decode_text(&old_bytes, &path)
                .map(|decoded| decoded.into_owned().into_bytes())
                .unwrap_or(old_bytes);
            write_text_file(&path, &contents)?;
            let new = contents.into_bytes();
            Ok((
                AppliedTextChange {
                    source: path.clone(),
                    destination: path.clone(),
                    old,
                    new,
                },
                PatchChange {
                    path,
                    kind: "add",
                    moved_to: None,
                    added_lines: None,
                    removed_lines: None,
                },
            ))
        }
        Hunk::Delete { path } => {
            let path = resolve_path(cwd, &path);
            let old_bytes = fs::read(&path).unwrap_or_default();
            let old = decode_text(&old_bytes, &path)
                .map(|decoded| decoded.into_owned().into_bytes())
                .unwrap_or(old_bytes);
            fs::remove_file(&path)
                .with_context(|| format!("Failed to delete file {}", path.display()))?;
            Ok((
                AppliedTextChange {
                    source: path.clone(),
                    destination: path.clone(),
                    old,
                    new: Vec::new(),
                },
                PatchChange {
                    path,
                    kind: "delete",
                    moved_to: None,
                    added_lines: None,
                    removed_lines: None,
                },
            ))
        }
        Hunk::Update {
            path,
            move_path,
            chunks,
        } => {
            let source = resolve_path(cwd, &path);
            let is_move = move_path.is_some();
            let destination = move_path
                .as_ref()
                .map(|path| resolve_path(cwd, path))
                .unwrap_or_else(|| source.clone());
            let original_bytes = fs::read(&source)
                .with_context(|| format!("Failed to read file to update {}", source.display()))?;
            let original = decode_text(&original_bytes, &source)?;
            let updated = derive_new_contents(&original, &source, &chunks)?;
            write_text_file(&destination, &updated)?;
            if is_move {
                fs::remove_file(&source)
                    .with_context(|| format!("Failed to remove original {}", source.display()))?;
            }
            Ok((
                AppliedTextChange {
                    source: source.clone(),
                    destination: destination.clone(),
                    old: original.into_owned().into_bytes(),
                    new: updated.into_bytes(),
                },
                PatchChange {
                    path: source,
                    kind: if is_move { "move" } else { "update" },
                    moved_to: is_move.then_some(destination),
                    added_lines: None,
                    removed_lines: None,
                },
            ))
        }
        Hunk::Replace {
            path,
            expected,
            old,
            new,
        } => {
            let path = resolve_path(cwd, &path);
            let original_bytes = fs::read(&path)
                .with_context(|| format!("Failed to read file to replace {}", path.display()))?;
            let original = decode_text(&original_bytes, &path)?;
            let actual = original.matches(&old).count();
            if actual != expected {
                bail!(
                    "Replace File expected {expected} matches in {}, found {actual}",
                    path.display()
                );
            }
            let updated = original.replace(&old, &new);
            write_text_file(&path, &updated)?;
            Ok((
                AppliedTextChange {
                    source: path.clone(),
                    destination: path.clone(),
                    old: original.into_owned().into_bytes(),
                    new: updated.into_bytes(),
                },
                PatchChange {
                    path,
                    kind: "update",
                    moved_to: None,
                    added_lines: None,
                    removed_lines: None,
                },
            ))
        }
    }
}

fn hunk_label(hunk: &Hunk) -> String {
    match hunk {
        Hunk::Add { path, .. } => format!("Add File: {}", path.display()),
        Hunk::Delete { path } => format!("Delete File: {}", path.display()),
        Hunk::Update {
            path, move_path, ..
        } => match move_path {
            Some(target) => format!(
                "Update File: {} (Move to: {})",
                path.display(),
                target.display()
            ),
            None => format!("Update File: {}", path.display()),
        },
        Hunk::Replace { path, .. } => format!("Replace File: {}", path.display()),
    }
}

fn derive_new_contents(original: &str, path: &Path, chunks: &[UpdateChunk]) -> Result<String> {
    let mut original_lines = original.split('\n').collect::<Vec<_>>();
    if original_lines.last().is_some_and(|line| line.is_empty()) {
        original_lines.pop();
    }
    let replacements = compute_replacements(&original_lines, path, chunks)?;
    let mut output = String::with_capacity(original.len());
    let mut first = true;
    let mut last_empty = true;
    let mut append = |line: &str| {
        if !first {
            output.push('\n');
        }
        first = false;
        last_empty = line.is_empty();
        output.push_str(line);
    };
    let mut cursor = 0;
    for (start, old_len, new_lines) in replacements {
        for line in &original_lines[cursor..start] {
            append(line);
        }
        for line in new_lines {
            append(line);
        }
        cursor = start + old_len;
    }
    for line in &original_lines[cursor..] {
        append(line);
    }
    if !last_empty {
        output.push('\n');
    }
    Ok(output)
}

fn compute_replacements<'a>(
    original_lines: &[&str],
    path: &Path,
    chunks: &'a [UpdateChunk],
) -> Result<Vec<(usize, usize, &'a [String])>> {
    let mut replacements = Vec::new();
    let mut line_index = 0;

    for chunk in chunks {
        if let Some(context) = &chunk.context {
            let Some(index) = seek_sequence(
                original_lines,
                std::slice::from_ref(context),
                line_index,
                false,
            ) else {
                bail!("Update context not found in {}: {context}", path.display());
            };
            line_index = index + 1;
        }

        if chunk.old_lines.is_empty() {
            let insertion_index = if original_lines.last().is_some_and(|line| line.is_empty()) {
                original_lines.len() - 1
            } else {
                original_lines.len()
            };
            replacements.push((insertion_index, 0, chunk.new_lines.as_slice()));
            continue;
        }

        let mut pattern = chunk.old_lines.as_slice();
        let mut new_lines = chunk.new_lines.as_slice();
        let mut found = seek_sequence(original_lines, pattern, line_index, chunk.end_of_file);
        if found.is_none() && pattern.last().is_some_and(String::is_empty) {
            pattern = &pattern[..pattern.len() - 1];
            if new_lines.last().is_some_and(String::is_empty) {
                new_lines = &new_lines[..new_lines.len() - 1];
            }
            found = seek_sequence(original_lines, pattern, line_index, chunk.end_of_file);
        }

        let Some(start) = found else {
            bail!(
                "Update hunk did not match target file {}.\nExpected lines:\n{}",
                path.display(),
                chunk.old_lines.join("\n")
            );
        };
        replacements.push((start, pattern.len(), new_lines));
        line_index = start + pattern.len();
    }

    replacements.sort_by_key(|(index, _, _)| *index);
    Ok(replacements)
}

fn render_git_patch(change: &AppliedTextChange) -> (String, Option<u32>, Option<u32>) {
    let (Ok(old), Ok(new)) = (
        std::str::from_utf8(&change.old),
        std::str::from_utf8(&change.new),
    ) else {
        return (String::new(), None, None);
    };
    let old_name = git_path(&change.source);
    let new_name = git_path(&change.destination);
    let mut options = diffy::DiffOptions::new();
    options
        .set_original_filename(old_name.clone())
        .set_modified_filename(new_name.clone());
    let patch = options.create_patch(old, new);
    let (added, removed) = count_diffy_patch_lines(&patch);
    (
        format!("diff --git {old_name} {new_name}\n{patch}"),
        Some(added),
        Some(removed),
    )
}

fn count_diffy_patch_lines(patch: &diffy::Patch<'_, str>) -> (u32, u32) {
    let mut added = 0u32;
    let mut removed = 0u32;
    for hunk in patch.hunks() {
        for line in hunk.lines() {
            match line {
                diffy::Line::Insert(_) => added = added.saturating_add(1),
                diffy::Line::Delete(_) => removed = removed.saturating_add(1),
                diffy::Line::Context(_) => {}
            }
        }
    }
    (added, removed)
}

/// Counts added/removed lines for `target_path` inside a git unified diff
/// (used for legacy transcripts recorded before `PatchChange` stored line counts).
pub fn count_patch_lines(patch: &str, target_path: &Path, single_file: bool) -> (u32, u32) {
    let mut starts = Vec::new();
    for (idx, _) in patch.match_indices("diff --git ") {
        if idx == 0 || patch.as_bytes()[idx - 1] == b'\n' {
            starts.push(idx);
        }
    }
    let normalized = git_path(target_path);
    let sections: Vec<&str> = if starts.is_empty() {
        vec![patch]
    } else {
        starts
            .iter()
            .enumerate()
            .map(|(i, &start)| {
                let end = starts.get(i + 1).copied().unwrap_or(patch.len());
                &patch[start..end]
            })
            .collect()
    };
    let mut total_added = 0u32;
    let mut total_removed = 0u32;
    for part in sections {
        let body = if part.starts_with("diff --git ") {
            part.split_once('\n').map_or("", |(_, rest)| rest)
        } else {
            part
        };
        let Ok(parsed) = diffy::Patch::from_str(body) else {
            continue;
        };
        let matches = single_file
            || [parsed.modified(), parsed.original()]
                .into_iter()
                .flatten()
                .any(|candidate| {
                    let clean = candidate.replace('\\', "/");
                    let stripped = clean
                        .strip_prefix("a/")
                        .or_else(|| clean.strip_prefix("b/"))
                        .unwrap_or(&clean);
                    normalized == stripped
                        || (normalized.len() > stripped.len()
                            && normalized.ends_with(stripped)
                            && normalized.as_bytes()[normalized.len() - stripped.len() - 1] == b'/')
                });
        if matches {
            let (added, removed) = count_diffy_patch_lines(&parsed);
            total_added = total_added.saturating_add(added);
            total_removed = total_removed.saturating_add(removed);
        }
    }
    (total_added, total_removed)
}

fn git_path(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

fn write_text_file(path: &Path, text: &str) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("Failed to create parent directory {}", parent.display()))?;
    }
    fs::write(path, text.as_bytes())
        .with_context(|| format!("Failed to write file {}", path.display()))
}

fn resolve_path(cwd: &Path, path: &Path) -> PathBuf {
    let resolved = if path.is_absolute() {
        path.to_path_buf()
    } else {
        cwd.join(path)
    };
    strip_verbatim_prefix(resolved)
}

fn strip_verbatim_prefix(path: PathBuf) -> PathBuf {
    #[cfg(windows)]
    {
        if let Some(text) = path.to_str() {
            if let Some(unc) = text.strip_prefix(r"\\?\UNC\") {
                return PathBuf::from(format!(r"\\{unc}"));
            }
            if let Some(stripped) = text.strip_prefix(r"\\?\") {
                return PathBuf::from(stripped);
            }
        }
    }
    path
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read_written_text(path: impl AsRef<Path>) -> String {
        let bytes = fs::read(path).unwrap();
        assert!(!bytes.starts_with(b"\xef\xbb\xbf"));
        String::from_utf8(bytes).unwrap()
    }

    #[test]
    fn add_overwrites_existing_file() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "old\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Add File: a.txt\n+new\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(read_written_text(dir.path().join("a.txt")), "new\n");
    }

    #[test]
    fn move_overwrites_existing_destination() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("source.txt"), "old\n").unwrap();
        fs::write(dir.path().join("destination.txt"), "existing\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: source.txt\n*** Move to: destination.txt\n@@\n-old\n+new\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert!(!dir.path().join("source.txt").exists());
        assert_eq!(
            read_written_text(dir.path().join("destination.txt")),
            "new\n"
        );
    }

    #[test]
    fn move_decodes_gbk_and_writes_utf8() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("source.txt"), b"\xd6\xd0\xce\xc4\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: source.txt\n*** Move to: destination.txt\n@@\n-中文\n+已移动\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert!(!dir.path().join("source.txt").exists());
        assert_eq!(
            read_written_text(dir.path().join("destination.txt")),
            "已移动\n"
        );
    }

    #[test]
    fn pure_addition_appends_to_end_of_file() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "one\ntwo\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n+three\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(
            read_written_text(dir.path().join("a.txt")),
            "one\ntwo\nthree\n"
        );
    }

    #[test]
    fn later_failure_preserves_earlier_changes() {
        let dir = tempfile::tempdir().unwrap();
        let applied = apply_patch(
            "*** Begin Patch\n*** Add File: created.txt\n+hello\n*** Update File: missing.txt\n@@\n-old\n+new\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        let failure = applied.failure.expect("failure is reported");
        assert_eq!(failure.step, 2);
        assert!(failure.operation.contains("Update File: missing.txt"));
        assert!(failure.error.contains("Failed to read file to update"));
        assert_eq!(applied.changes.len(), 1);
        assert_eq!(applied.changes[0].kind, "add");
        assert!(applied.skipped.is_empty());
        assert_eq!(read_written_text(dir.path().join("created.txt")), "hello\n");
    }

    #[test]
    fn failure_reports_skipped_operations() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("keep.txt"), "keep\n").unwrap();
        let applied = apply_patch(
            "*** Begin Patch\n*** Add File: created.txt\n+hello\n*** Update File: missing.txt\n@@\n-old\n+new\n*** Delete File: keep.txt\n*** Add File: later.txt\n+later\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        let failure = applied.failure.expect("failure is reported");
        assert_eq!(failure.step, 2);
        assert_eq!(
            applied.skipped,
            ["Delete File: keep.txt", "Add File: later.txt"]
        );
        assert_eq!(applied.changes.len(), 1);
        assert!(dir.path().join("keep.txt").exists());
        assert!(!dir.path().join("later.txt").exists());
        assert_eq!(read_written_text(dir.path().join("created.txt")), "hello\n");
    }

    #[test]
    fn repeated_update_hunks_see_prior_file_changes() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "one\ntwo\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+ONE\n*** Update File: a.txt\n@@\n-two\n+TWO\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(read_written_text(dir.path().join("a.txt")), "ONE\nTWO\n");
    }

    #[test]
    fn update_appends_final_newline() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "old").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n-old\n+new\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(read_written_text(dir.path().join("a.txt")), "new\n");
    }

    #[test]
    fn multiple_chunks_apply_against_original_line_positions() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "one\ntwo\nthree\nfour\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n-two\n+TWO\n@@\n-four\n+FOUR\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(
            read_written_text(dir.path().join("a.txt")),
            "one\nTWO\nthree\nFOUR\n"
        );
    }

    #[test]
    fn end_of_file_marker_requires_tail_match() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "first\nsecond\nthird\n").unwrap();
        let applied = apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n-first\n+FIRST\n*** End of File\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        let failure = applied.failure.expect("failure is reported");
        assert!(failure.error.contains("did not match target file"));
        assert!(applied.changes.is_empty());
    }

    #[test]
    fn unicode_punctuation_is_fuzzy_matched() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "value — quoted “text”\n").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n-value - quoted \"text\"\n+updated\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(read_written_text(dir.path().join("a.txt")), "updated\n");
    }

    #[test]
    fn empty_patch_is_rejected_at_application_time() {
        let dir = tempfile::tempdir().unwrap();
        let error = apply_patch("*** Begin Patch\n*** End Patch", dir.path()).unwrap_err();
        assert_eq!(error.to_string(), "No files were modified.");
    }

    #[test]
    fn replace_file_replaces_every_exact_match() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "old value\nkeep\nold value\n").unwrap();
        let applied = apply_patch(
            "*** Begin Patch\n*** Replace File: a.txt\n*** Expected: 2\n@@\n-old value\n+new value\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(
            read_written_text(dir.path().join("a.txt")),
            "new value\nkeep\nnew value\n"
        );
        assert_eq!(applied.changes[0].kind, "update");
        assert!(applied.git_patch.contains("+new value"));
    }

    #[test]
    fn replace_file_count_mismatch_does_not_write_the_file() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), "old\nold\n").unwrap();
        let applied = apply_patch(
            "*** Begin Patch\n*** Replace File: a.txt\n*** Expected: 1\n@@\n-old\n+new\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        let failure = applied.failure.expect("failure is reported");
        assert!(failure.error.contains("expected 1 matches"));
        assert!(applied.changes.is_empty());
        assert_eq!(
            fs::read_to_string(dir.path().join("a.txt")).unwrap(),
            "old\nold\n"
        );
    }

    #[test]
    fn update_decodes_gbk_and_writes_utf8() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(
            dir.path().join("a.txt"),
            b"\xd6\xd0\xce\xc4\xc4\xda\xc8\xdd\n",
        )
        .unwrap();
        apply_patch(
            "*** Begin Patch\n*** Update File: a.txt\n@@\n-中文内容\n+中文已更新\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(read_written_text(dir.path().join("a.txt")), "中文已更新\n");
    }

    #[test]
    fn replace_decodes_windows_1252_and_writes_utf8() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.txt"), b"caf\xe9 caf\xe9").unwrap();
        apply_patch(
            "*** Begin Patch\n*** Replace File: a.txt\n*** Expected: 2\n@@\n-café\n+cafe\n*** End Patch",
            dir.path(),
        )
        .unwrap();
        assert_eq!(read_written_text(dir.path().join("a.txt")), "cafe cafe");
    }
}
