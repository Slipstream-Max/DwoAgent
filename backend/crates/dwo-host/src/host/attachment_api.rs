use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use dwo_agent_service::{ContentBlock, MessageContent, SessionId};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::io::AsyncWriteExt;

use dwo_platform::attachment::unique_attachment_path;
pub(super) use dwo_platform::attachment::{display_path as friendly_path, file_uri_from_path};

use super::Host;

/// Per-file ceiling for desktop attachments uploaded over a remote connection.
pub(crate) const ATTACHMENT_MAX_BYTES: u64 = 50 * 1024 * 1024;

/// 512 KiB keeps one base64 JSON frame comfortably below typical WebSocket
/// message limits while still making a 50 MiB upload only ~100 round trips.
pub(super) const ATTACHMENT_CHUNK_BYTES: usize = 512 * 1024;
const MAX_ACTIVE_UPLOADS: usize = 32;

const DRAFT_TTL: Duration = Duration::from_secs(7 * 24 * 60 * 60);

pub(crate) struct AttachmentUpload {
    owner: String,
    name: String,
    size: u64,
    received: u64,
    temp_path: PathBuf,
    final_dir: PathBuf,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BeginParam {
    owner: String,
    name: String,
    size: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ChunkParam {
    upload_id: String,
    offset: u64,
    data: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct UploadIdParam {
    upload_id: String,
}

impl Host {
    pub(crate) async fn dispatch_attachment(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "attachment.begin" => {
                let params: BeginParam = serde_json::from_value(params)?;
                self.attachment_begin(params).await
            }
            "attachment.chunk" => {
                let params: ChunkParam = serde_json::from_value(params)?;
                self.attachment_chunk(params).await
            }
            "attachment.finish" => {
                let params: UploadIdParam = serde_json::from_value(params)?;
                self.attachment_finish(&params.upload_id).await
            }
            "attachment.abort" => {
                let params: UploadIdParam = serde_json::from_value(params)?;
                self.attachment_abort(&params.upload_id).await
            }
            other => bail!("unknown attachment method: {other}"),
        }
    }

    async fn attachment_begin(self: &Arc<Self>, params: BeginParam) -> Result<Value> {
        let owner = validate_owner(&params.owner)?;
        ensure!(
            params.size <= ATTACHMENT_MAX_BYTES,
            "attachment exceeds the 50 MiB upload limit"
        );
        if let Some(session) = owner.strip_prefix("session-") {
            let id = SessionId::parse(session).map_err(anyhow::Error::msg)?;
            // Reject uploads aimed at a session that no longer exists.
            self.service.status(&id).await?;
        }

        let root = attachment_root(&self.profile_root);
        let incoming = root.join(".incoming");
        let final_dir = root.join(owner);
        tokio::fs::create_dir_all(&incoming).await?;

        let upload_id = uuid::Uuid::new_v4().simple().to_string();
        let temp_path = incoming.join(format!("{upload_id}.part"));
        let file = tokio::fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&temp_path)
            .await
            .with_context(|| format!("create upload temp {}", temp_path.display()))?;
        file.sync_all().await.ok();
        drop(file);

        let mut uploads = self.uploads.lock().await;
        if uploads.len() >= MAX_ACTIVE_UPLOADS {
            drop(uploads);
            tokio::fs::remove_file(&temp_path).await.ok();
            bail!("too many active attachment uploads");
        }
        uploads.insert(
            upload_id.clone(),
            AttachmentUpload {
                owner: owner.to_string(),
                name: sanitize_filename(&params.name),
                size: params.size,
                received: 0,
                temp_path,
                final_dir,
            },
        );
        drop(uploads);
        Ok(json!({
            "uploadId": upload_id,
            "chunkSize": ATTACHMENT_CHUNK_BYTES,
            "maxBytes": ATTACHMENT_MAX_BYTES,
        }))
    }

    async fn attachment_chunk(self: &Arc<Self>, params: ChunkParam) -> Result<Value> {
        ensure!(
            params.data.len() <= (ATTACHMENT_CHUNK_BYTES * 4 / 3) + 8,
            "attachment chunk is too large"
        );
        let bytes = STANDARD
            .decode(params.data.as_bytes())
            .context("attachment chunk is not valid base64")?;
        ensure!(!bytes.is_empty(), "attachment chunk is empty");

        let mut uploads = self.uploads.lock().await;
        let upload = uploads
            .get_mut(&params.upload_id)
            .context("unknown attachment upload id")?;
        ensure!(
            params.offset == upload.received,
            "attachment chunk offset does not match the received byte count"
        );
        let received = upload
            .received
            .checked_add(bytes.len() as u64)
            .context("attachment size overflow")?;
        ensure!(
            received <= upload.size,
            "attachment chunk exceeds the declared file size"
        );
        let mut file = tokio::fs::OpenOptions::new()
            .append(true)
            .open(&upload.temp_path)
            .await
            .with_context(|| format!("open upload temp {}", upload.temp_path.display()))?;
        file.write_all(&bytes).await?;
        file.flush().await?;
        upload.received = received;
        Ok(json!({"received": received}))
    }

    async fn attachment_finish(self: &Arc<Self>, upload_id: &str) -> Result<Value> {
        let mut uploads = self.uploads.lock().await;
        let upload = uploads
            .get(upload_id)
            .context("unknown attachment upload id")?;
        ensure!(
            upload.received == upload.size,
            "attachment upload is incomplete"
        );
        let upload = uploads
            .remove(upload_id)
            .expect("attachment upload disappeared under the same lock");
        drop(uploads);

        tokio::fs::create_dir_all(&upload.final_dir).await?;
        let destination = unique_attachment_path(&upload.final_dir, &upload.name).await?;
        tokio::fs::rename(&upload.temp_path, &destination)
            .await
            .with_context(|| {
                format!(
                    "move upload {} to {}",
                    upload.temp_path.display(),
                    destination.display()
                )
            })?;
        Ok(json!({
            "path": friendly_path(&destination),
            "uri": file_uri_from_path(&destination),
            "name": destination.file_name().and_then(|name| name.to_str()).unwrap_or(&upload.name),
            "size": upload.size,
            "owner": upload.owner,
        }))
    }

    async fn attachment_abort(self: &Arc<Self>, upload_id: &str) -> Result<Value> {
        let upload = self.uploads.lock().await.remove(upload_id);
        if let Some(upload) = upload {
            dwo_platform::file_guard::release_tree(&upload.temp_path);
            tokio::fs::remove_file(&upload.temp_path).await.ok();
        }
        Ok(json!({"aborted": true}))
    }

    /// Resolve staged `ContentBlock::Image` entries uploaded via `attachment.*`
    /// (`data.is_empty()` with `uri: Some(file_uri)` inside this profile's
    /// desktop attachment directory) into raw base64 image blocks so downstream
    /// `normalize_prompt_images` can encode them once to WebP q90.
    pub(super) async fn resolve_staged_prompt_images(
        &self,
        content: MessageContent,
    ) -> Result<MessageContent> {
        let needs_resolution = content.as_blocks().iter().any(|block| {
            matches!(
                block,
                ContentBlock::Image {
                    data,
                    uri: Some(_),
                    ..
                } if data.is_empty()
            )
        });
        if !needs_resolution {
            return Ok(content);
        }

        let root = attachment_root(&self.profile_root);
        let canonical_root = tokio::fs::canonicalize(&root)
            .await
            .with_context(|| format!("attachment directory not found: {}", root.display()))?;
        let incoming_root = canonical_root.join(".incoming");

        let mut blocks = Vec::with_capacity(content.as_blocks().len());
        for block in content.as_blocks() {
            let ContentBlock::Image {
                mime_type,
                data,
                uri: Some(uri),
                annotations,
                meta,
            } = block
            else {
                blocks.push(block.clone());
                continue;
            };
            if !data.is_empty() {
                blocks.push(block.clone());
                continue;
            }
            let raw_path = path_from_file_uri(uri)?;
            let canonical_path = tokio::fs::canonicalize(&raw_path)
                .await
                .with_context(|| format!("staged image attachment not found: {uri}"))?;
            ensure!(
                canonical_path.starts_with(&canonical_root)
                    && !canonical_path.starts_with(&incoming_root),
                "staged image attachment path must stay inside the attachment directory"
            );
            let metadata = tokio::fs::metadata(&canonical_path)
                .await
                .with_context(|| format!("stat staged image {}", canonical_path.display()))?;
            ensure!(
                metadata.is_file(),
                "staged image attachment is not a regular file"
            );
            ensure!(
                metadata.len() <= ATTACHMENT_MAX_BYTES,
                "staged image attachment exceeds the 50 MiB limit"
            );
            let bytes = tokio::fs::read(&canonical_path)
                .await
                .with_context(|| format!("read staged image {}", canonical_path.display()))?;
            blocks.push(ContentBlock::Image {
                mime_type: mime_type.clone(),
                data: STANDARD.encode(&bytes),
                uri: None,
                annotations: annotations.clone(),
                meta: meta.clone(),
            });
        }
        Ok(MessageContent::blocks(blocks))
    }
}

pub(crate) async fn cleanup_incoming_attachments(profile_root: &Path) {
    let incoming = attachment_root(profile_root).join(".incoming");
    let Ok(mut entries) = tokio::fs::read_dir(&incoming).await else {
        return;
    };
    while let Ok(Some(entry)) = entries.next_entry().await {
        let path = entry.path();
        dwo_platform::file_guard::release_tree(&path);
        if entry.file_type().await.is_ok_and(|kind| kind.is_dir()) {
            let _ = tokio::fs::remove_dir_all(&path).await;
        } else {
            let _ = tokio::fs::remove_file(&path).await;
        }
    }
}

/// Draft uploads never become part of a session directory (the session may not
/// exist yet), so expire abandoned draft owner directories after a week.
pub(crate) async fn cleanup_stale_draft_attachments(profile_root: &Path) {
    let root = attachment_root(profile_root);
    let Ok(mut entries) = tokio::fs::read_dir(&root).await else {
        return;
    };
    let cutoff = SystemTime::now().checked_sub(DRAFT_TTL);
    while let Ok(Some(entry)) = entries.next_entry().await {
        let name = entry.file_name();
        if !name.to_string_lossy().starts_with("draft-") {
            continue;
        }
        let Ok(metadata) = entry.metadata().await else {
            continue;
        };
        let Ok(modified) = metadata.modified() else {
            continue;
        };
        if cutoff.is_some_and(|cutoff| modified < cutoff) {
            let path = entry.path();
            dwo_platform::file_guard::release_tree(&path);
            let _ = tokio::fs::remove_dir_all(path).await;
        }
    }
}

fn attachment_root(profile_root: &Path) -> PathBuf {
    profile_root.join("runtime/attachments/desktop")
}

fn validate_owner(owner: &str) -> Result<&str> {
    ensure!(!owner.is_empty(), "attachment owner is empty");
    ensure!(owner.len() <= 100, "attachment owner is too long");
    ensure!(
        owner
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_')),
        "attachment owner contains invalid characters"
    );
    ensure!(
        owner.starts_with("session-") || owner.starts_with("draft-"),
        "attachment owner must start with session- or draft-"
    );
    Ok(owner)
}

fn sanitize_filename(raw: &str) -> String {
    let name = dwo_platform::attachment::sanitize_filename(raw, Some(180));
    if name.is_empty() {
        "attachment".to_string()
    } else {
        name
    }
}

fn percent_decode_utf8(input: &str) -> Result<String> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            ensure!(
                i + 2 < bytes.len(),
                "truncated percent-encoding in file URI"
            );
            let hi = (bytes[i + 1] as char)
                .to_digit(16)
                .context("invalid hex digit in file URI")?;
            let lo = (bytes[i + 2] as char)
                .to_digit(16)
                .context("invalid hex digit in file URI")?;
            out.push(((hi << 4) | lo) as u8);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).context("file URI path is not valid UTF-8")
}

pub(super) fn path_from_file_uri(uri: &str) -> Result<PathBuf> {
    let rest = uri
        .strip_prefix("file://")
        .context("staged image uri must use the file:// scheme")?;
    if let Some(path_part) = rest.strip_prefix('/') {
        let decoded = percent_decode_utf8(path_part)?;
        #[cfg(windows)]
        {
            let bytes = decoded.as_bytes();
            if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
                return Ok(PathBuf::from(decoded.replace('/', "\\")));
            }
            return Ok(PathBuf::from(format!("/{decoded}").replace('/', "\\")));
        }
        #[cfg(not(windows))]
        {
            return Ok(PathBuf::from(format!("/{decoded}")));
        }
    }
    #[cfg(windows)]
    {
        ensure!(!rest.is_empty(), "empty file URI");
        let decoded = percent_decode_utf8(rest)?;
        Ok(PathBuf::from(format!(r"\\{}", decoded.replace('/', "\\"))))
    }
    #[cfg(not(windows))]
    {
        bail!("staged image file URI must not include a remote authority");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[test]
    fn owner_must_stay_inside_the_attachment_root() {
        assert!(validate_owner("session-123").is_ok());
        assert!(validate_owner("draft-deadbeef").is_ok());
        assert!(validate_owner("../escape").is_err());
        assert!(validate_owner("session-../../escape").is_err());
        assert!(validate_owner("other-123").is_err());
    }

    #[test]
    fn filenames_are_sanitized_and_never_empty() {
        assert_eq!(sanitize_filename("../a:b?.txt"), "_a_b_.txt");
        assert_eq!(sanitize_filename("   "), "attachment");
        assert_eq!(sanitize_filename("CON.txt"), "_CON.txt");
    }

    #[test]
    fn file_uris_encode_spaces_and_windows_drives() {
        assert_eq!(
            file_uri_from_path(Path::new(r"C:\Users\a b\报告.pdf")),
            "file:///C:/Users/a%20b/%E6%8A%A5%E5%91%8A.pdf"
        );
        assert_eq!(
            file_uri_from_path(Path::new("/home/user/a b.txt")),
            "file:///home/user/a%20b.txt"
        );
        assert_eq!(
            file_uri_from_path(Path::new(r"\\?\C:\Users\a b\报告.pdf")),
            "file:///C:/Users/a%20b/%E6%8A%A5%E5%91%8A.pdf"
        );
        assert_eq!(
            friendly_path(Path::new(r"\\?\C:\Users\a b\报告.pdf")),
            r"C:\Users\a b\报告.pdf"
        );
    }

    #[tokio::test]
    async fn remote_upload_round_trips_into_the_desktop_attachment_directory() {
        let root = tempfile::tempdir().unwrap();
        let config = write_test_profile(root.path());
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let begin = host
            .handle_method(
                "attachment.begin",
                json!({"owner": "draft-test", "name": "a b?.txt", "size": 5}),
            )
            .await
            .unwrap();
        let upload_id = begin["uploadId"].as_str().unwrap();
        host.handle_method(
            "attachment.chunk",
            json!({
                "uploadId": upload_id,
                "offset": 0,
                "data": STANDARD.encode(b"hello"),
            }),
        )
        .await
        .unwrap();
        let finish = host
            .handle_method("attachment.finish", json!({"uploadId": upload_id}))
            .await
            .unwrap();

        let path = finish["path"].as_str().unwrap();
        assert_eq!(std::fs::read_to_string(path).unwrap(), "hello");
        assert!(
            path.replace('\\', "/")
                .contains("attachments/desktop/draft-test")
        );
        assert!(path.ends_with("a b_.txt"));
        assert!(finish["uri"].as_str().unwrap().starts_with("file:///"));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn resolve_staged_prompt_images_reads_uploaded_bytes_and_blocks_escape() {
        let root = tempfile::tempdir().unwrap();
        let config = write_test_profile(root.path());
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();

        let payload = b"\x89PNG\r\n\x1a\nfake-png-bytes";
        let begin = host
            .handle_method(
                "attachment.begin",
                json!({"owner": "draft-img", "name": "pasted.png", "size": payload.len()}),
            )
            .await
            .unwrap();
        let upload_id = begin["uploadId"].as_str().unwrap();
        host.handle_method(
            "attachment.chunk",
            json!({
                "uploadId": upload_id,
                "offset": 0,
                "data": STANDARD.encode(payload),
            }),
        )
        .await
        .unwrap();
        let finish = host
            .handle_method("attachment.finish", json!({"uploadId": upload_id}))
            .await
            .unwrap();
        let uri = finish["uri"].as_str().unwrap().to_string();

        let staged = MessageContent::blocks(vec![ContentBlock::Image {
            mime_type: "image/png".to_string(),
            data: String::new(),
            uri: Some(uri),
            annotations: None,
            meta: None,
        }]);
        let resolved = host.resolve_staged_prompt_images(staged).await.unwrap();
        match &resolved.as_blocks()[0] {
            ContentBlock::Image {
                mime_type,
                data,
                uri,
                ..
            } => {
                assert_eq!(mime_type, "image/png");
                assert_eq!(STANDARD.decode(data).unwrap(), payload);
                assert!(uri.is_none());
            }
            other => panic!("expected image block, got {other:?}"),
        }

        // Escape outside attachment root must be rejected.
        let secret = root.path().join("outside.png");
        std::fs::write(&secret, b"secret").unwrap();
        let escaped = MessageContent::blocks(vec![ContentBlock::Image {
            mime_type: "image/png".to_string(),
            data: String::new(),
            uri: Some(file_uri_from_path(&secret)),
            annotations: None,
            meta: None,
        }]);
        assert!(host.resolve_staged_prompt_images(escaped).await.is_err());

        host.shutdown().await;
    }
}
