//! The block list is immutable. Status updates and transport receipts skip media bytes.
use anyhow::{Result, bail};
use dwo_context::{ContentBlock, EmbeddedResourceContents, MessageContent};
use rusqlite::{Connection, Row, params};
use serde::{Serialize, de::DeserializeOwned};

fn encode<T: Serialize>(value: &Option<T>) -> Result<Option<Vec<u8>>> {
    Ok(value.as_ref().map(serde_json::to_vec).transpose()?)
}

fn decode<T: DeserializeOwned>(row: &Row<'_>, name: &str) -> Result<Option<T>> {
    Ok(row
        .get::<_, Option<Vec<u8>>>(name)?
        .as_deref()
        .map(serde_json::from_slice)
        .transpose()?)
}

pub(super) fn insert(db: &Connection, seq: i64, content: &MessageContent) -> Result<()> {
    let mut stmt = db.prepare_cached(
        "INSERT INTO a2a_message_parts(inbox_seq,part_no,kind,text_value,media_data,mime_type,uri,
          link_name,link_title,link_description,link_size,annotations,block_meta,resource_meta)
         VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
    )?;
    for (pos, block) in content.as_blocks().iter().enumerate() {
        let (mut text, mut media, mut mime, mut uri) = (None, None, None, None);
        let (mut name, mut title, mut description, mut size) = (None, None, None, None);
        let mut resource_meta = None;
        let (kind, annotations, meta) = match block {
            ContentBlock::Text {
                text: body,
                annotations,
                meta,
            } => {
                text = Some(body.as_str());
                ("text", annotations, meta)
            }
            ContentBlock::Image {
                mime_type,
                data,
                uri: url,
                annotations,
                meta,
            } => {
                mime = Some(mime_type);
                media = Some(data);
                uri = url.as_ref();
                ("image", annotations, meta)
            }
            ContentBlock::Audio {
                mime_type,
                data,
                annotations,
                meta,
            } => {
                mime = Some(mime_type);
                media = Some(data);
                ("audio", annotations, meta)
            }
            ContentBlock::Resource {
                resource,
                annotations,
                meta,
            } => {
                let kind = match resource {
                    EmbeddedResourceContents::Text {
                        uri: url,
                        mime_type,
                        text: body,
                        meta,
                    } => {
                        uri = Some(url);
                        mime = mime_type.as_ref();
                        text = Some(body.as_str());
                        resource_meta = encode(meta)?;
                        "resource_text"
                    }
                    EmbeddedResourceContents::Blob {
                        uri: url,
                        mime_type,
                        blob,
                        meta,
                    } => {
                        uri = Some(url);
                        mime = mime_type.as_ref();
                        media = Some(blob);
                        resource_meta = encode(meta)?;
                        "resource_blob"
                    }
                };
                (kind, annotations, meta)
            }
            ContentBlock::ResourceLink {
                uri: url,
                name: n,
                mime_type,
                title: t,
                description: d,
                size: s,
                annotations,
                meta,
            } => {
                uri = Some(url);
                mime = mime_type.as_ref();
                name = Some(n);
                title = t.as_ref();
                description = d.as_ref();
                size = *s;
                ("resource_link", annotations, meta)
            }
        };
        stmt.execute(params![
            seq,
            pos,
            kind,
            text,
            media,
            mime,
            uri,
            name,
            title,
            description,
            size,
            encode(annotations)?,
            encode(meta)?,
            resource_meta
        ])?;
    }
    Ok(())
}

pub(super) fn read(db: &Connection, seq: i64) -> Result<MessageContent> {
    let mut stmt =
        db.prepare_cached("SELECT * FROM a2a_message_parts WHERE inbox_seq=? ORDER BY part_no")?;
    let mut rows = stmt.query([seq])?;
    let mut blocks = Vec::new();
    while let Some(row) = rows.next()? {
        let annotations = decode(row, "annotations")?;
        let meta = decode(row, "block_meta")?;
        let kind = row.get_ref("kind")?.as_str()?;
        blocks.push(match kind {
            "text" => ContentBlock::Text {
                text: row.get::<_, String>("text_value")?.into(),
                annotations,
                meta,
            },
            "image" => ContentBlock::Image {
                mime_type: row.get("mime_type")?,
                data: row.get("media_data")?,
                uri: row.get("uri")?,
                annotations,
                meta,
            },
            "audio" => ContentBlock::Audio {
                mime_type: row.get("mime_type")?,
                data: row.get("media_data")?,
                annotations,
                meta,
            },
            "resource_text" | "resource_blob" => {
                let uri = row.get("uri")?;
                let mime_type = row.get("mime_type")?;
                let extension = decode(row, "resource_meta")?;
                let resource = if kind == "resource_text" {
                    EmbeddedResourceContents::Text {
                        uri,
                        mime_type,
                        text: row.get("text_value")?,
                        meta: extension,
                    }
                } else {
                    EmbeddedResourceContents::Blob {
                        uri,
                        mime_type,
                        blob: row.get("media_data")?,
                        meta: extension,
                    }
                };
                ContentBlock::Resource {
                    resource,
                    annotations,
                    meta,
                }
            }
            "resource_link" => ContentBlock::ResourceLink {
                uri: row.get("uri")?,
                name: row.get("link_name")?,
                mime_type: row.get("mime_type")?,
                title: row.get("link_title")?,
                description: row.get("link_description")?,
                size: row.get("link_size")?,
                annotations,
                meta,
            },
            _ => bail!("unknown A2A message block type {kind}"),
        });
    }
    Ok(MessageContent::blocks(blocks))
}
