//! File names and file URIs shared by desktop and channel attachments.

use std::path::{Path, PathBuf};

use anyhow::{Result, bail};

/// Choose a free name. This does not reserve the path for concurrent writes.
pub async fn unique_attachment_path(directory: &Path, filename: &str) -> Result<PathBuf> {
    let original = directory.join(filename);
    if !tokio::fs::try_exists(&original).await? {
        return Ok(original);
    }
    let path = Path::new(filename);
    let stem = path
        .file_stem()
        .and_then(|value| value.to_str())
        .unwrap_or("file");
    let extension = path.extension().and_then(|value| value.to_str());
    for index in 2..=u32::MAX {
        let candidate = match extension {
            Some(extension) => directory.join(format!("{stem}-{index}.{extension}")),
            None => directory.join(format!("{stem}-{index}")),
        };
        if !tokio::fs::try_exists(&candidate).await? {
            return Ok(candidate);
        }
    }
    bail!("could not allocate a unique attachment filename")
}

/// Leave the empty-name fallback to the caller. Desktop uploads limit the
/// cleaned name before checking for a reserved Windows device name.
pub fn sanitize_filename(raw: &str, max_chars: Option<usize>) -> String {
    let cleaned = raw.replace(|c: char| c.is_control() || r#"<>:"/\|?*"#.contains(c), "_");
    let mut name: String = cleaned
        .trim_matches(['.', ' '])
        .chars()
        .take(max_chars.unwrap_or(usize::MAX))
        .collect();
    let stem = Path::new(&name)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_uppercase();
    if matches!(
        stem.as_bytes(),
        b"CON"
            | b"PRN"
            | b"AUX"
            | b"NUL"
            | [b'C', b'O', b'M', b'1'..=b'9']
            | [b'L', b'P', b'T', b'1'..=b'9']
    ) {
        name.insert(0, '_');
    }
    name
}

/// `Path::to_string_lossy` keeps Windows' verbatim prefix (`\\?\C:\...`).
/// That prefix is useful inside Windows APIs but ugly in a prompt and wrong
/// inside a `file:` URI, so strip it before showing a path to the agent.
pub fn display_path(path: &Path) -> String {
    let raw = path.to_string_lossy();
    if let Some(rest) = raw.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = raw.strip_prefix(r"\\?\") {
        rest.to_string()
    } else {
        raw.into_owned()
    }
}

pub fn file_uri_from_path(path: &Path) -> String {
    let normalized = display_path(path).replace('\\', "/");
    let encoded = normalized
        .bytes()
        .map(|byte| match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'/' | b':' | b'.' | b'-' | b'_' | b'~' => {
                (byte as char).to_string()
            }
            _ => format!("%{byte:02X}"),
        })
        .collect::<String>();
    if encoded.starts_with("//") {
        format!("file:{encoded}")
    } else if encoded.starts_with('/') {
        format!("file://{encoded}")
    } else {
        format!("file:///{encoded}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filenames_preserve_caller_policy_and_device_names() {
        assert_eq!(sanitize_filename(" .. ", None), "");
        assert_eq!(sanitize_filename(" .com9.txt ", None), "_com9.txt");
        assert_eq!(sanitize_filename("Lpt0", None), "Lpt0");
        assert_eq!(sanitize_filename(r#"a\b/c:?*|<">"#, None), "a_b_c_______");
        assert_eq!(sanitize_filename("中文文件.txt", Some(2)), "中文");
        assert_eq!(sanitize_filename("NULx", Some(3)), "_NUL");
        assert_eq!(
            file_uri_from_path(Path::new(r"\\?\UNC\server\files\a b")),
            "file://server/files/a%20b"
        );
    }

    #[tokio::test]
    async fn picks_the_first_free_suffix_before_the_extension() {
        let dir = tempfile::tempdir().unwrap();
        for name in ["a.b.txt", "a.b-2.txt"] {
            std::fs::write(dir.path().join(name), []).unwrap();
        }
        assert_eq!(
            unique_attachment_path(dir.path(), "a.b.txt").await.unwrap(),
            dir.path().join("a.b-3.txt")
        );
    }
}
