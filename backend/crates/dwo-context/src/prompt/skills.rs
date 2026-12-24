use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use super::{stable_fingerprint, xml_escape};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SkillSnapshot {
    pub name: String,
    pub description: String,
    pub path: PathBuf,
    pub fingerprint: String,
    #[serde(default)]
    pub id: String,
}

#[derive(Debug, Default, Deserialize)]
struct SkillFrontmatter {
    name: Option<String>,
    description: Option<String>,
}

/// Stable identifier for a managed skill installed under `<profile>/.agents/skills/<dir_name>`.
pub fn managed_skill_id(dir_name: &str) -> String {
    format!("managed:{dir_name}")
}

/// Stable identifier for an external or workspace skill directory.
pub fn external_skill_id(skill_dir: &Path) -> String {
    let resolved = std::fs::canonicalize(skill_dir).unwrap_or_else(|_| skill_dir.to_path_buf());
    normalize_path_key(&resolved)
}

/// Normalize a skill ID (`managed:<name>` or directory path) for case-consistent comparison.
pub fn normalize_skill_id(id: &str) -> String {
    let trimmed = id.trim();
    if let Some(rest) = trimmed.strip_prefix("managed:") {
        return format!("managed:{}", rest.trim());
    }
    normalize_path_str(trimmed)
}

fn normalize_path_key(path: &Path) -> String {
    normalize_path_str(&path.to_string_lossy())
}

fn normalize_path_str(raw: &str) -> String {
    let stripped = raw
        .strip_prefix(r"\\?\UNC\")
        .map(|rest| format!("//{rest}"))
        .or_else(|| raw.strip_prefix(r"\\?\").map(ToOwned::to_owned))
        .unwrap_or_else(|| raw.to_string());
    let slashes = stripped.replace('\\', "/");
    let trimmed = slashes.trim_end_matches('/');
    if cfg!(windows) {
        trimmed.to_ascii_lowercase()
    } else {
        trimmed.to_string()
    }
}

/// Scan either a single skill directory (itself containing `SKILL.md`) or a parent
/// directory containing one or more `<child>/SKILL.md` subdirectories.
pub(crate) fn scan_source(
    source_path: &Path,
    managed: bool,
) -> Result<Vec<SkillSnapshot>, SkillScanError> {
    if !source_path.is_dir() {
        return Ok(Vec::new());
    }
    if !managed && source_path.join("SKILL.md").is_file() {
        return Ok(vec![read_skill_dir(source_path, false)?]);
    }
    let mut entries = std::fs::read_dir(source_path)?.collect::<Result<Vec<_>, _>>()?;
    entries.sort_by_key(std::fs::DirEntry::file_name);
    let mut skills = Vec::new();
    for entry in entries {
        if entry
            .file_name()
            .to_string_lossy()
            .eq_ignore_ascii_case(".disabled")
        {
            continue;
        }
        let dir = entry.path();
        if !dir.join("SKILL.md").is_file() {
            continue;
        }
        skills.push(read_skill_dir(&dir, managed)?);
    }
    skills.sort_by(|left, right| left.name.cmp(&right.name).then(left.path.cmp(&right.path)));
    Ok(skills)
}

fn read_skill_dir(skill_dir: &Path, managed: bool) -> Result<SkillSnapshot, SkillScanError> {
    let path = skill_dir.join("SKILL.md");
    let bytes = std::fs::read(&path)?;
    let text = std::str::from_utf8(&bytes).map_err(|source| SkillScanError::Utf8 {
        path: path.clone(),
        source,
    })?;
    let metadata = parse_frontmatter(text).map_err(|source| SkillScanError::Frontmatter {
        path: path.clone(),
        source: Box::new(source),
    })?;
    let dir_name = skill_dir
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    let id = if managed {
        managed_skill_id(&dir_name)
    } else {
        external_skill_id(skill_dir)
    };
    Ok(SkillSnapshot {
        name: metadata.name.unwrap_or(dir_name),
        description: metadata.description.unwrap_or_default(),
        path: std::fs::canonicalize(&path).unwrap_or(path),
        fingerprint: stable_fingerprint(&bytes),
        id,
    })
}

fn parse_frontmatter(text: &str) -> Result<SkillFrontmatter, serde_saphyr::Error> {
    let Some(rest) = text.strip_prefix("---") else {
        return Ok(SkillFrontmatter::default());
    };
    let rest = rest
        .strip_prefix("\r\n")
        .or_else(|| rest.strip_prefix('\n'));
    let Some(rest) = rest else {
        return Ok(SkillFrontmatter::default());
    };
    let end = rest.find("\n---\n").or_else(|| rest.find("\r\n---\r\n"));
    let Some(end) = end else {
        return Ok(SkillFrontmatter::default());
    };
    serde_saphyr::from_str(&rest[..end])
}

pub(crate) fn render_catalog(skills: &[SkillSnapshot]) -> String {
    if skills.is_empty() {
        return String::new();
    }
    let entries = skills
        .iter()
        .map(|skill| {
            format!(
                "<skill name=\"{}\" path=\"{}\">{}</skill>",
                xml_escape(&skill.name),
                xml_escape(&skill.path.display().to_string()),
                xml_escape(&skill.description)
            )
        })
        .collect::<Vec<_>>()
        .join("\n");
    format!(
        "<skills>\nRead the matching SKILL.md before using a listed skill.\n{entries}\n</skills>"
    )
}

#[derive(Debug, thiserror::Error)]
pub(crate) enum SkillScanError {
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error("skill file is not UTF-8: {path}")]
    Utf8 {
        path: PathBuf,
        #[source]
        source: std::str::Utf8Error,
    },
    #[error("invalid skill frontmatter: {path}")]
    Frontmatter {
        path: PathBuf,
        #[source]
        source: Box<serde_saphyr::Error>,
    },
}
