use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use chrono::{Datelike, Local};
use dwo_agent_service::{ContentBlock, SessionId};

pub use dwo_platform::attachment::file_uri_from_path;
use dwo_platform::attachment::unique_attachment_path;

use super::render::display_path;

pub fn attachment_directory(profile_root: &Path, channel: &str, session_id: &SessionId) -> PathBuf {
    let now = Local::now();
    profile_root
        .join("runtime")
        .join("attachments")
        .join(channel)
        .join(format!("{:04}", now.year()))
        .join(format!("{:02}", now.month()))
        .join(format!("{:02}", now.day()))
        .join(session_id.as_str())
}

pub fn sanitize_filename(raw: &str) -> String {
    dwo_platform::attachment::sanitize_filename(raw, None)
}

pub async fn reserve_inbound_path(
    profile_root: &Path,
    channel: &str,
    session_id: &SessionId,
    raw_name: &str,
    default_name: &str,
) -> Result<PathBuf> {
    let directory = attachment_directory(profile_root, channel, session_id);
    tokio::fs::create_dir_all(&directory).await?;
    let filename = sanitize_filename(raw_name);
    let filename = if filename.is_empty() {
        default_name.to_string()
    } else {
        filename
    };
    unique_attachment_path(&directory, &filename).await
}

pub async fn save_inbound(
    profile_root: &Path,
    channel: &str,
    session_id: &SessionId,
    raw_name: &str,
    default_name: &str,
    bytes: &[u8],
    fallback_mime: &str,
) -> Result<ContentBlock> {
    let destination =
        reserve_inbound_path(profile_root, channel, session_id, raw_name, default_name).await?;
    tokio::fs::write(&destination, bytes)
        .await
        .with_context(|| format!("write {channel} attachment {}", destination.display()))?;
    let mime_type = media_mime_type(&destination, fallback_mime);
    local_file_resource(&destination, &mime_type)
}

pub fn local_file_resource(path: &Path, mime_type: &str) -> Result<ContentBlock> {
    let path = std::fs::canonicalize(path)
        .with_context(|| format!("resolve downloaded media {}", path.display()))?;
    let metadata = std::fs::metadata(&path)?;
    let name = path
        .file_name()
        .and_then(|value| value.to_str())
        .unwrap_or("attachment")
        .to_string();
    Ok(ContentBlock::ResourceLink {
        uri: file_uri_from_path(&path),
        name,
        mime_type: Some(mime_type.to_string()),
        title: None,
        description: Some(format!("Local path: {}", display_path(&path))),
        size: i64::try_from(metadata.len()).ok(),
        annotations: None,
        meta: None,
    })
}

pub fn media_mime_type(path: &Path, fallback: &str) -> String {
    match path
        .extension()
        .and_then(|extension| extension.to_str())
        .map(str::to_ascii_lowercase)
        .as_deref()
    {
        Some("jpg") | Some("jpeg") => "image/jpeg",
        Some("png") => "image/png",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("bmp") => "image/bmp",
        Some("pdf") => "application/pdf",
        Some("txt") => "text/plain",
        Some("md") | Some("markdown") => "text/markdown",
        Some("json") => "application/json",
        Some("yaml") | Some("yml") => "application/yaml",
        Some("mp3") => "audio/mpeg",
        Some("wav") => "audio/wav",
        Some("ogg") => "audio/ogg",
        Some("m4a") => "audio/mp4",
        Some("mp4") => "video/mp4",
        Some("mov") => "video/quicktime",
        Some("webm") => "video/webm",
        _ => fallback,
    }
    .to_string()
}
