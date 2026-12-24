//! Binary download is deliberately separate from workspace search. The caller
//! cannot supply an alternate working directory, and no file handle or content
//! is retained between bounded, independently authorized requests.

use std::fs::Metadata;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};

use anyhow::{Context, Result, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use dwo_agent_service::{SessionId, SessionServiceError};
use dwo_protocol::TypedRpcError;
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tokio::sync::Semaphore;

use super::{Host, file_uri_from_path, friendly_path};
use crate::host::attachment_api::{ATTACHMENT_CHUNK_BYTES, path_from_file_uri};

static READERS: Semaphore = Semaphore::const_new(8);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ReadParams {
    session_id: String,
    path: String,
    #[serde(default)]
    offset: u64,
    length: Option<usize>,
    version: Option<String>,
}

impl Host {
    /// Project the retained conversation onto download targets, including
    /// turns outside the client's loaded history. Never enumerate the project
    /// directory or open the files just to populate an activity sheet.
    pub(in crate::host) async fn session_artifact_paths(
        &self,
        id: &SessionId,
    ) -> Result<Vec<String>> {
        let _permit = READERS.acquire().await?;
        let (root, candidates) = self.service.session_artifacts(id).await?;
        let profile = PathBuf::from(friendly_path(&self.profile_root));
        let workspace = PathBuf::from(friendly_path(&root));
        let mut paths = Vec::new();
        for candidate in candidates {
            let Ok((path, needs_link)) =
                download_path(&profile, &workspace, id.as_str(), &candidate)
            else {
                continue;
            };
            if needs_link
                && !self
                    .service
                    .has_prompt_resource_link(id, file_uri_from_path(&path))
                    .await?
            {
                continue;
            }
            paths.push(candidate);
        }
        Ok(paths)
    }

    pub(super) async fn read_workspace_chunk(&self, params: Value) -> Result<Value> {
        let params: ReadParams = serde_json::from_value(params)?;
        let length = params.length.unwrap_or(ATTACHMENT_CHUNK_BYTES);
        ensure!(
            length <= ATTACHMENT_CHUNK_BYTES,
            TypedRpcError::invalid_params("chunk exceeds 512 KiB")
        );
        ensure!(
            params.offset == 0 || params.version.is_some(),
            TypedRpcError::invalid_params("version required to continue download")
        );
        ensure!(
            params.version.as_ref().is_none_or(|v| v.len() == 64),
            TypedRpcError::invalid_params("invalid file version")
        );

        ensure!(
            params.session_id.len() <= 256,
            TypedRpcError::invalid_params("invalid session ID")
        );
        let id = SessionId::parse(params.session_id).map_err(TypedRpcError::invalid_params)?;
        let permit = READERS.acquire().await?;
        let workspace = self
            .service
            .active_workspace_root(&id)
            .await
            .map_err(|e| match e {
                SessionServiceError::SessionNotFound(_) => {
                    TypedRpcError::not_found("session not found")
                }
                _ => TypedRpcError::unavailable("session workspace unavailable"),
            })?;
        let profile = PathBuf::from(friendly_path(&self.profile_root));
        let workspace = PathBuf::from(friendly_path(&workspace));
        let (path, needs_link) = download_path(&profile, &workspace, id.as_str(), &params.path)
            .map_err(|e| TypedRpcError::permission_denied(e.to_string()))?;
        if needs_link {
            ensure!(
                self.service
                    .has_prompt_resource_link(&id, file_uri_from_path(&path))
                    .await?,
                TypedRpcError::permission_denied("attachment does not belong to this session")
            );
        }
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            read_chunk(&path, &id, params.offset, length, params.version.as_deref())
        })
        .await?
    }
}

/// The boolean indicates a draft upload which requires an exact prompt link.
/// Check the registered root before touching the requested path on disk.
fn download_path(
    profile: &Path,
    workspace: &Path,
    id: &str,
    input: &str,
) -> Result<(PathBuf, bool)> {
    ensure!(
        !input.is_empty() && input.len() <= 8192 && !input.contains('\0'),
        "invalid download path"
    );
    let requested = if input.starts_with("file:///") {
        let path = path_from_file_uri(input)?;
        ensure!(path.is_absolute(), "expected an absolute file URI");
        path
    } else {
        ensure!(!input.contains("://"), "expected a local file");
        PathBuf::from(input)
    };
    ensure!(
        !requested.components().any(|c| c == Component::ParentDir),
        "parent traversal denied"
    );
    let path = if requested.is_absolute() {
        requested
    } else {
        ensure!(
            !requested.has_root()
                && !matches!(requested.components().next(), Some(Component::Prefix(_))),
            "invalid path prefix"
        );
        workspace.join(requested)
    };
    ensure!(
        path.is_absolute() && path.file_name().is_some(),
        "expected an absolute file path"
    );

    if let Ok(relative) = path.strip_prefix(profile.join("runtime/attachments")) {
        let parts: Vec<_> = relative
            .iter()
            .map(|s| s.to_str().unwrap_or_default())
            .collect();
        let needs_link = match parts.as_slice() {
            ["desktop", owner, _] if owner.strip_prefix("session-") == Some(id) || *owner == id => {
                false
            }
            ["desktop", owner, _]
                if owner.starts_with("draft-") || uuid::Uuid::parse_str(owner).is_ok() =>
            {
                true
            }
            [channel, year, month, day, owner, _]
                if *channel != "desktop"
                    && *owner == id
                    && year.len() == 4
                    && month.len() == 2
                    && day.len() == 2
                    && [year, month, day]
                        .iter()
                        .all(|s| s.bytes().all(|b| b.is_ascii_digit())) =>
            {
                false
            }
            _ => anyhow::bail!("attachment does not belong to this session"),
        };
        return Ok((path, needs_link));
    }

    ensure!(
        workspace.parent().is_some() && path != workspace && path.starts_with(workspace),
        "file outside session workspace"
    );
    // A broad project root such as a home directory must not expose profile
    // configuration, credentials, another workspace or the session database.
    if path.starts_with(profile) {
        let managed = profile.join("runtime/workspaces");
        ensure!(
            workspace.starts_with(&managed) && workspace != managed,
            "private profile path"
        );
    }
    Ok((path, false))
}

fn file_version(path: &Path, id: &SessionId, identity: u128, meta: &Metadata) -> Result<String> {
    let mut hash = Sha256::new();
    hash.update(id.as_str().as_bytes());
    hash.update([0]);
    hash.update(path.as_os_str().as_encoded_bytes());
    hash.update(identity.to_le_bytes());
    hash.update(meta.len().to_le_bytes());
    let stamp = match meta.modified()?.duration_since(std::time::UNIX_EPOCH) {
        Ok(after) => after.as_nanos() as i128,
        Err(before) => -(before.duration().as_nanos() as i128),
    };
    hash.update(stamp.to_le_bytes());
    Ok(format!("{:x}", hash.finalize()))
}

fn read_chunk(
    path: &Path,
    id: &SessionId,
    offset: u64,
    length: usize,
    expected: Option<&str>,
) -> Result<Value> {
    let (mut file, identity) =
        dwo_platform::scoped_file::open_regular(path).map_err(|e| {
            match e.downcast_ref::<std::io::Error>().map(std::io::Error::kind) {
                Some(std::io::ErrorKind::NotFound) => TypedRpcError::not_found("file not found"),
                Some(std::io::ErrorKind::WouldBlock) => TypedRpcError::unavailable("file is busy"),
                _ => TypedRpcError::permission_denied("file is not available for download"),
            }
        })?;
    let meta = file.metadata()?;
    let size = meta.len();
    let version = file_version(path, id, identity, &meta)?;
    ensure!(
        expected.is_none_or(|v| v == version),
        TypedRpcError::conflict("file changed during download")
    );
    ensure!(
        offset <= size,
        TypedRpcError::invalid_params("offset exceeds file size")
    );
    let mut bytes = vec![0; (size - offset).min(length as u64) as usize];
    if !bytes.is_empty() {
        file.seek(SeekFrom::Start(offset))?;
        file.read_exact(&mut bytes).map_err(|e| match e.kind() {
            std::io::ErrorKind::UnexpectedEof => {
                TypedRpcError::conflict("file changed during download")
            }
            _ => TypedRpcError::unavailable("file read failed"),
        })?;
        ensure!(
            file_version(path, id, identity, &file.metadata()?)? == version,
            TypedRpcError::conflict("file changed during download")
        );
    }
    Ok(json!({
        "name": path.file_name().and_then(|s| s.to_str()).context("missing file name")?,
        "size": size,
        "offset": offset,
        "version": version,
        "data": STANDARD.encode(&bytes),
        "eof": offset + bytes.len() as u64 == size,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bounded_download_and_file_changes() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = PathBuf::from(friendly_path(&dir.path().canonicalize()?));
        let file = root.join("资料 01.bin");
        std::fs::write(&file, [0u8, 1, 2, 255])?;
        let id = SessionId::new();
        let first = read_chunk(&file, &id, 0, 3, None)?;
        let version = first["version"].as_str().unwrap();
        assert_eq!(first["size"], 4);
        assert_eq!(first["data"], "AAEC");
        assert_eq!(first["eof"], false);
        let tail = read_chunk(&file, &id, 3, 3, Some(version))?;
        assert_eq!(tail["data"], "/w==");
        assert_eq!(tail["eof"], true);
        std::fs::write(&file, b"updated")?;
        assert!(read_chunk(&file, &id, 3, 3, Some(version)).is_err());
        std::fs::hard_link(&file, root.join("alias"))?;
        assert!(read_chunk(&file, &id, 0, 1, None).is_err());
        Ok(())
    }

    #[test]
    fn workspace_and_attachment_boundaries() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = PathBuf::from(friendly_path(&dir.path().canonicalize()?));
        let profile = root.join("profile");
        let workspace = root.join("project");
        let check = |input: &str| download_path(&profile, &workspace, "session-a", input);
        let attachment = |owner: &str| {
            file_uri_from_path(
                &profile
                    .join("runtime/attachments/desktop")
                    .join(owner)
                    .join("a b.pdf"),
            )
        };
        assert_eq!(
            check("src/main.rs")?,
            (workspace.join("src/main.rs"), false)
        );
        assert!(!check(&attachment("session-session-a"))?.1);
        assert!(check(&attachment("draft-123"))?.1);
        assert!(check(&attachment("session-session-b")).is_err());
        assert!(check(&attachment(".incoming")).is_err());
        assert!(check("../secret").is_err());
        assert!(check("file://server/share").is_err());
        assert!(check(&file_uri_from_path(&root.join("secret"))).is_err());
        assert!(download_path(&profile, &root, "session-a", "profile/config.json").is_err());
        Ok(())
    }
}
