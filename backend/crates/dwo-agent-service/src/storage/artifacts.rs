//! A read-only projection over the retained turns. Forks and rewinds therefore
//! share the same history boundary as the conversation, without a second index.

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::LazyLock;

use anyhow::Result;
use regex::Regex;
use rusqlite::{Connection, params, types::ValueRef};
use serde::Deserialize;

use super::{SqliteSessionRepository, cas::load_artifact_fields};
use crate::{FileChange, SessionId};

#[derive(Deserialize)]
struct Entry {
    payload: ArtifactEvent,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum ArtifactEvent {
    FileChanged {
        changes: Vec<FileChange>,
    },
    #[serde(alias = "assistant_interrupted")]
    AssistantCompleted {
        content: String,
    },
    #[serde(other)]
    Other,
}

impl SqliteSessionRepository {
    pub(crate) async fn session_artifacts(
        &self,
        id: &SessionId,
        root: PathBuf,
    ) -> Result<Vec<String>> {
        let id = id.clone();
        self.read(move |conn, _| {
            let mut files = Artifacts::new(&root);
            let mut stmt = conn.prepare_cached(
                "SELECT ordinal,first_seq,spine FROM turns WHERE session=?1 ORDER BY ordinal",
            )?;
            let mut rows = stmt.query([id.as_str()])?;
            while let Some(row) = rows.next()? {
                if let ValueRef::Blob(spine) | ValueRef::Text(spine) = row.get_ref(2)? {
                    let text = std::str::from_utf8(spine)?;
                    // Full answers can end in a deliverable link beyond the
                    // 16K-character spine preview. Never parse the cut-off text.
                    if !text.lines().any(|l| {
                        l.contains(r#""spine_truncated":true"#)
                            && l.contains(r#""kind":"assistant_"#)
                    }) {
                        for line in text
                            .lines()
                            .filter(|l| l.contains("](") || l.contains(r#""kind":"file_changed""#))
                        {
                            files.apply(serde_json::from_str::<Entry>(line)?.payload);
                        }
                        continue;
                    }
                }
                files.read_full_turn(conn, &id, row.get(0)?, row.get(1)?)?;
            }
            Ok(files.finish())
        })
        .await
    }
}

struct Artifacts {
    root: PathBuf,
    entries: HashMap<String, (usize, String)>,
    order: usize,
}

impl Artifacts {
    fn new(root: &Path) -> Self {
        Self {
            root: PathBuf::from(dwo_platform::strip_windows_verbatim(root)),
            entries: HashMap::new(),
            order: 0,
        }
    }

    fn read_full_turn(
        &mut self,
        conn: &Connection,
        id: &SessionId,
        ordinal: i64,
        first: i64,
    ) -> Result<()> {
        let mut stmt = conn.prepare_cached(
            "SELECT d.tree,d.tree_codec FROM events e JOIN documents d ON d.id=e.document
             WHERE e.session=?1 AND e.history=1 AND e.seq>=?2 AND e.seq<COALESCE(
               (SELECT first_seq FROM turns WHERE session=?1 AND ordinal>?3 ORDER BY ordinal LIMIT 1),
               9223372036854775807)
             ORDER BY e.seq",
        )?;
        let mut rows = stmt.query(params![id.as_str(), first, ordinal])?;
        while let Some(row) = rows.next()? {
            if let Some(payload) =
                load_artifact_fields(conn, row.get_ref(0)?.as_bytes()?, row.get(1)?)?
            {
                self.apply(serde_json::from_value(payload)?);
            }
        }
        Ok(())
    }

    fn key(&self, path: &Path) -> String {
        let path = self.root.join(dwo_platform::strip_windows_verbatim(path));
        let normalized: PathBuf = path.components().collect();
        let text = normalized.to_string_lossy();
        if cfg!(windows) {
            text.to_lowercase()
        } else {
            text.into_owned()
        }
    }

    fn add(&mut self, path: &Path) {
        if path.file_name().is_none() || path.components().any(|c| c == Component::ParentDir) {
            return;
        }
        self.order += 1;
        let key = self.key(path);
        self.entries.insert(
            key,
            (self.order, dwo_platform::strip_windows_verbatim(path)),
        );
    }

    fn apply(&mut self, event: ArtifactEvent) {
        match event {
            ArtifactEvent::FileChanged { changes } => {
                for change in changes {
                    let key = self.key(&change.path);
                    match change.kind.as_str() {
                        "add" | "create" => self.add(&change.path),
                        "delete" | "remove" => {
                            self.entries.remove(&key);
                        }
                        "move" | "rename" => {
                            if let Some(target) = &change.moved_to
                                && self.entries.remove(&key).is_some()
                            {
                                self.add(target);
                            }
                        }
                        _ if self.entries.contains_key(&key) => self.add(&change.path),
                        _ => {}
                    }
                }
            }
            ArtifactEvent::AssistantCompleted { content } => {
                visit_links(&content, |path| self.add(path));
            }
            ArtifactEvent::Other => {}
        }
    }

    fn finish(self) -> Vec<String> {
        let mut values: Vec<_> = self.entries.into_values().collect();
        values.sort_unstable_by_key(|(order, _)| std::cmp::Reverse(*order));
        values.into_iter().map(|(_, path)| path).collect()
    }
}

/// Inline links and images in assistant prose only. Do not assume a fixed
/// extension list: generated installers and extensionless output are valid.
fn visit_links(content: &str, mut add: impl FnMut(&Path)) {
    static LINKS: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r#"(?x)
            \x60+[^\x60]*\x60+
            | \[[^\]\n]*\]\(\s*
              (?: <([^>\n]+)> | ((?:\\[()]|[^()\s]|\([^()\n]*\))+) )
              (?:\s+(?:"[^"\n]*"|'[^'\n]*'|\([^)\n]*\)))?\s*\)
        "#,
        )
        .unwrap()
    });
    static LOCATION: LazyLock<Regex> = LazyLock::new(|| Regex::new(r":\d+(?::\d+)?$").unwrap());
    static DRIVE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^/[a-zA-Z]:[\\/]").unwrap());
    let mut fence: Option<(char, usize)> = None;
    for line in content.lines() {
        let line = line.trim_start();
        if let Some((ch, width)) = fence {
            let rest = line.trim_start_matches(ch);
            if line.len() - rest.len() >= width && rest.trim().is_empty() {
                fence = None;
            }
            continue;
        }
        if line.starts_with("\x60\x60\x60") || line.starts_with("~~~") {
            let ch = line.chars().next().unwrap();
            fence = Some((ch, line.len() - line.trim_start_matches(ch).len()));
            continue;
        }
        if !line.contains("](") {
            continue;
        }
        for caps in LINKS.captures_iter(line) {
            let Some(raw) = caps.get(1).or_else(|| caps.get(2)) else {
                continue;
            };
            let text = raw.as_str().split(['#', '?']).next().unwrap_or_default();
            let local = LOCATION.replace(text, "");
            if local.starts_with("file://") && !local.starts_with("file:///") {
                continue;
            }
            let local = local.strip_prefix("file://").unwrap_or(&local);
            let Ok(decoded) = percent_encoding::percent_decode_str(local).decode_utf8() else {
                continue;
            };
            let path = decoded.replace(r"\(", "(").replace(r"\)", ")");
            let path = if DRIVE.is_match(&path) {
                &path[1..]
            } else {
                &path
            };
            if path.is_empty()
                || path.len() > 8192
                || path.contains('\0')
                || path.starts_with("//")
                || path.starts_with(r"\\")
                || path.split_once(':').is_some_and(|(scheme, rest)| {
                    scheme.len() != 1 || !rest.starts_with(['/', '\\'])
                })
            {
                continue;
            }
            add(Path::new(path));
        }
    }
}
