use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use base64::Engine;
use chardetng::{EncodingDetector, Iso2022JpDetection, Utf8Detection};
use dwo_context::{ContentBlock, MessageContent};
use encoding_rs::{DecoderResult, Encoding};
use serde_json::{Map, Value, json};

use crate::call::{DEFAULT_READ_FILE_LINES, ReadFileArgs, ReadFileEntry};

const MAX_TEXT_OUTPUT_BYTES: usize = 20_000;
const MAX_BATCH_TEXT_OUTPUT_BYTES: usize = 80_000;
const TEXT_SCAN_BUFFER_BYTES: usize = 64 * 1024;

pub(crate) struct ReadFileOutput {
    pub output: Value,
    pub model: String,
    pub model_context: Vec<MessageContent>,
    pub read_paths: Vec<PathBuf>,
}

enum SingleReadResult {
    Text {
        output: Value,
        content_bytes: usize,
        canonical: PathBuf,
    },
    Image {
        image: Value,
        block: ContentBlock,
        canonical: PathBuf,
    },
    Deferred,
}

pub(crate) async fn execute(
    args: ReadFileArgs,
    cwd: &Path,
    allow_image_input: bool,
) -> Result<ReadFileOutput> {
    let cwd = cwd.to_path_buf();
    // Decoding, line scanning and image processing belong off the async workers.
    tokio::task::spawn_blocking(move || {
        read_files(args, &cwd, allow_image_input, MAX_BATCH_TEXT_OUTPUT_BYTES)
    })
    .await?
}

fn read_files(
    args: ReadFileArgs,
    cwd: &Path,
    allow_image_input: bool,
    batch_text_budget: usize,
) -> Result<ReadFileOutput> {
    if args.files.len() == 1 {
        let entry = &args.files[0];
        let resolved = resolve_path(cwd, &entry.path);
        return match read_entry(entry, &resolved, allow_image_input, MAX_TEXT_OUTPUT_BYTES)? {
            SingleReadResult::Image {
                image,
                block,
                canonical,
            } => Ok(ReadFileOutput {
                output: json!({
                    "status": "completed",
                    "image": image,
                }),
                model: String::new(),
                model_context: vec![MessageContent::blocks(vec![block])],
                read_paths: vec![canonical],
            }),
            SingleReadResult::Text {
                output, canonical, ..
            } => {
                let model = model_text(&resolved, &output);
                Ok(ReadFileOutput {
                    output,
                    model,
                    model_context: Vec::new(),
                    read_paths: vec![canonical],
                })
            }
            SingleReadResult::Deferred => unreachable!("single file always has full text budget"),
        };
    }

    let mut remaining_text_budget = batch_text_budget;
    let mut file_outputs = Vec::with_capacity(args.files.len());
    let mut model_sections = Vec::with_capacity(args.files.len());
    let mut image_blocks = Vec::new();
    let mut read_paths: Vec<PathBuf> = Vec::new();
    let mut succeeded = 0usize;
    let mut failed = 0usize;
    let mut deferred = 0usize;

    for entry in &args.files {
        let resolved = resolve_path(cwd, &entry.path);
        let requested_path = entry.path.to_string_lossy().into_owned();
        let text_budget = MAX_TEXT_OUTPUT_BYTES.min(remaining_text_budget);
        match read_entry(entry, &resolved, allow_image_input, text_budget) {
            Ok(SingleReadResult::Text {
                mut output,
                content_bytes,
                canonical,
            }) => {
                remaining_text_budget = remaining_text_budget.saturating_sub(content_bytes);
                model_sections.push(model_text(&resolved, &output));
                if let Some(obj) = output.as_object_mut() {
                    obj.insert("path".to_string(), json!(requested_path));
                    obj.insert("status".to_string(), json!("completed"));
                }
                file_outputs.push(output);
                push_unique_path(&mut read_paths, canonical);
                succeeded += 1;
            }
            Ok(SingleReadResult::Image {
                image,
                block,
                canonical,
            }) => {
                image_blocks.push(block);
                let image_index = image_blocks.len();
                model_sections.push(image_model_text(&resolved, image_index, &image));
                file_outputs.push(json!({
                    "path": requested_path,
                    "status": "completed",
                    "image": image,
                }));
                push_unique_path(&mut read_paths, canonical);
                succeeded += 1;
            }
            Ok(SingleReadResult::Deferred) => {
                model_sections.push(format!(
                    "deferred {} (batch text budget reached)\n[continue: cursor={}, offset={}]",
                    resolved.display(),
                    entry.cursor,
                    entry.offset
                ));
                file_outputs.push(json!({
                    "path": requested_path,
                    "status": "deferred",
                    "next_cursor": entry.cursor,
                    "next_offset": entry.offset,
                    "note": format!(
                        "batch text budget ({batch_text_budget} bytes) reached; read this file in a subsequent read_file call"
                    ),
                }));
                deferred += 1;
            }
            Err(error) => {
                let message = format!("{error:#}");
                model_sections.push(format!("error {}: {message}", resolved.display()));
                file_outputs.push(json!({
                    "path": requested_path,
                    "status": "error",
                    "error": message,
                }));
                failed += 1;
            }
        }
    }

    let status = if succeeded == 0 && deferred == 0 {
        "error"
    } else if failed == 0 && deferred == 0 {
        "completed"
    } else {
        "partial"
    };
    let mut output = json!({
        "status": status,
        "files": file_outputs,
    });
    if status == "error" {
        output["error"] = json!(format!("All {} files failed to read.", args.files.len()));
    }
    let model_context = if image_blocks.is_empty() {
        Vec::new()
    } else {
        vec![MessageContent::blocks(image_blocks)]
    };

    Ok(ReadFileOutput {
        output,
        model: model_sections.join("\n\n"),
        model_context,
        read_paths,
    })
}

fn push_unique_path(paths: &mut Vec<PathBuf>, candidate: PathBuf) {
    if !paths.iter().any(|existing| existing == &candidate) {
        paths.push(candidate);
    }
}

fn read_entry(
    args: &ReadFileEntry,
    path: &Path,
    allow_image_input: bool,
    text_budget: usize,
) -> Result<SingleReadResult> {
    let mut file = std::fs::File::open(path).with_context(|| format!("read {}", path.display()))?;
    let mut prefix = Vec::with_capacity(16);
    (&mut file).take(16).read_to_end(&mut prefix)?;
    if image_mime_type(&prefix).is_some() {
        if !allow_image_input {
            bail!("the selected model does not support image input");
        }
        if args.cursor != 1 {
            bail!("cursor is only valid when reading text files");
        }
        if args.line_count != DEFAULT_READ_FILE_LINES {
            bail!("line_count is only valid when reading text files");
        }
        if args.offset != 0 {
            bail!("offset is only valid when reading text files");
        }
        let limit = crate::images::MAX_IMAGE_FILE_BYTES;
        let file_len = file.metadata()?.len();
        anyhow::ensure!(
            file_len <= limit,
            "image exceeds 32 MiB; resize it before reading"
        );
        let mut bytes = prefix;
        bytes.try_reserve_exact((file_len as usize).saturating_sub(bytes.len()))?;
        (&mut file)
            .take(limit + 1 - bytes.len() as u64)
            .read_to_end(&mut bytes)?;
        anyhow::ensure!(
            bytes.len() as u64 <= limit,
            "image exceeds 32 MiB; resize it before reading"
        );
        let normalized = crate::images::normalize_image(&bytes)?;
        let data = base64::engine::general_purpose::STANDARD.encode(&normalized.data);
        let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        return Ok(SingleReadResult::Image {
            image: json!({
                "path": canonical.to_string_lossy().into_owned(),
                "mime_type": normalized.mime_type,
                "width": normalized.width,
                "height": normalized.height,
                "original_width": normalized.original_width,
                "original_height": normalized.original_height,
                "resized": normalized.resized,
                "bytes": normalized.data.len(),
                "original_bytes": bytes.len(),
            }),
            block: ContentBlock::image(normalized.mime_type, data),
            canonical,
        });
    }
    if text_budget < 4 {
        return Ok(SingleReadResult::Deferred);
    }
    let bom = Encoding::for_bom(&prefix);
    let (mut encoding, bom_len) = bom.unwrap_or((encoding_rs::UTF_8, 0));
    let mut page = scan_text(
        &mut file,
        path,
        args,
        encoding,
        bom_len,
        bom.is_none(),
        text_budget,
    )?;
    if page.is_none() && bom.is_none() {
        // Detection and decoding use fixed buffers, including legacy encodings.
        file.seek(SeekFrom::Start(0))?;
        let mut detector = EncodingDetector::new(Iso2022JpDetection::Deny);
        let mut bytes = [0; TEXT_SCAN_BUFFER_BYTES];
        loop {
            let count = file.read(&mut bytes)?;
            anyhow::ensure!(
                !bytes[..count].contains(&0),
                "{} is not recognized text",
                path.display()
            );
            detector.feed(&bytes[..count], count == 0);
            if count == 0 {
                break;
            }
        }
        encoding = detector.guess(None, Utf8Detection::Deny);
        page = scan_text(&mut file, path, args, encoding, 0, true, text_budget)?;
    }
    let mut output =
        page.with_context(|| format!("{} is not valid {} text", path.display(), encoding.name()))?;
    if (bom.is_some() || encoding != encoding_rs::UTF_8)
        && let Some(output) = output.as_object_mut()
    {
        output.insert("encoding".to_string(), json!(encoding.name()));
    }
    let content_bytes = output["content"].as_str().map_or(0, str::len);
    let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    Ok(SingleReadResult::Text {
        output,
        content_bytes,
        canonical,
    })
}

fn scan_text(
    file: &mut (impl Read + Seek),
    path: &Path,
    args: &ReadFileEntry,
    encoding: &'static Encoding,
    bom_len: usize,
    reject_nul: bool,
    text_budget: usize,
) -> Result<Option<Value>> {
    file.seek(SeekFrom::Start(bom_len as u64))?;
    let mut decoder = encoding.new_decoder_without_bom_handling();
    let mut input = [0; TEXT_SCAN_BUFFER_BYTES];
    let mut output = [0; TEXT_SCAN_BUFFER_BYTES];
    let mut page = TextPage::new(args.cursor, args.line_count, args.offset, text_budget)?;
    loop {
        let count = file.read(&mut input)?;
        anyhow::ensure!(
            !reject_nul || !input[..count].contains(&0),
            "{} is not recognized text",
            path.display()
        );
        let mut remaining = &input[..count];
        loop {
            let (result, read, written) =
                decoder.decode_to_utf8_without_replacement(remaining, &mut output, count == 0);
            page.push(std::str::from_utf8(&output[..written]).expect("decoder produced UTF-8"))?;
            remaining = &remaining[read..];
            match result {
                DecoderResult::InputEmpty => break,
                DecoderResult::OutputFull => {}
                DecoderResult::Malformed(..) => return Ok(None),
            }
        }
        if count == 0 {
            break;
        }
    }
    Ok(Some(page.finish()?))
}

fn resolve_path(cwd: &Path, path: &Path) -> PathBuf {
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        cwd.join(path)
    }
}

fn image_mime_type(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("image/jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP" {
        Some("image/webp")
    } else {
        None
    }
}

/// Counts all lines while retaining only the requested page. Pending CR/LF
/// preserves str::lines semantics across decoding buffers, even for huge lines.
struct TextPage {
    cursor: usize,
    offset: usize,
    line_count: usize,
    budget: usize,
    content: String,
    line: usize,
    column: usize,
    pending_cr: bool,
    line_ended: bool,
    emitted_on_line: bool,
    done: bool,
    end: (usize, usize),
    next: Option<(usize, usize)>,
    newlines: usize,
    has_text: bool,
    ends_with_newline: bool,
}

impl TextPage {
    fn new(cursor: usize, line_count: usize, offset: usize, budget: usize) -> Result<Self> {
        anyhow::ensure!(
            cursor > 0 && line_count > 0 && budget >= 4,
            "invalid text page bounds"
        );
        Ok(Self {
            cursor,
            offset,
            line_count,
            budget,
            content: String::new(),
            line: 1,
            column: 0,
            pending_cr: false,
            line_ended: false,
            emitted_on_line: false,
            done: false,
            end: (0, 0),
            next: None,
            newlines: 0,
            has_text: false,
            ends_with_newline: false,
        })
    }

    fn push(&mut self, text: &str) -> Result<()> {
        self.newlines += text.matches('\n').count();
        if !text.is_empty() {
            self.has_text = true;
            self.ends_with_newline = text.ends_with('\n');
        }
        if self.done {
            return Ok(());
        }
        let mut text = text;
        while self.line < self.cursor {
            let Some(newline) = text.find('\n') else {
                return Ok(());
            };
            self.line += 1;
            text = &text[newline + 1..];
        }
        for ch in text.chars() {
            if self.line_ended {
                self.end_line(true)?;
                self.line += 1;
                self.column = 0;
                self.line_ended = false;
                self.emitted_on_line = false;
            }
            if self.done {
                break;
            }
            if self.pending_cr {
                self.pending_cr = false;
                if ch != '\n' {
                    self.character('\r');
                }
            }
            match ch {
                '\r' => self.pending_cr = true,
                '\n' => self.line_ended = true,
                _ => self.character(ch),
            }
        }
        Ok(())
    }

    fn character(&mut self, ch: char) {
        if !self.done
            && self.line >= self.cursor
            && (self.line != self.cursor || self.column >= self.offset)
        {
            if self.content.len() + ch.len_utf8() > self.budget {
                self.end = (self.line, self.column);
                self.next = Some(self.end);
                self.done = true;
            } else {
                self.content.push(ch);
                self.emitted_on_line = true;
            }
        }
        self.column += 1;
    }

    fn end_line(&mut self, has_next: bool) -> Result<()> {
        if self.line == self.cursor && self.offset > self.column {
            bail!(
                "offset {} is past the end of line {} ({} chars)",
                self.offset,
                self.line,
                self.column
            );
        }
        if self.done || self.line < self.cursor {
            return Ok(());
        }
        self.end = (self.line, self.column);
        if !has_next {
            self.done = true;
        } else if self.content.len() == self.budget
            || (self.emitted_on_line && self.line - self.cursor + 1 == self.line_count)
        {
            self.next = Some(self.end);
            self.done = true;
        } else {
            self.content.push('\n');
            if self.content.len() == self.budget || self.line - self.cursor + 1 == self.line_count {
                self.next = Some((self.line + 1, 0));
                self.done = true;
            }
        }
        Ok(())
    }

    fn finish(mut self) -> Result<Value> {
        if self.pending_cr && !self.done {
            self.character('\r');
        }
        let total_lines = self.newlines + usize::from(self.has_text && !self.ends_with_newline);
        if self.cursor > total_lines && !(self.cursor == 1 && total_lines == 0) {
            bail!(
                "cursor {} is past the end of the file ({total_lines} lines)",
                self.cursor
            );
        }
        if total_lines == 0 {
            anyhow::ensure!(
                self.offset == 0,
                "offset {} is past the end of an empty file",
                self.offset
            );
        } else if !self.done {
            self.end_line(false)?;
        }
        let mut output = Map::new();
        output.insert("content".to_string(), json!(self.content));
        output.insert("start_line".to_string(), json!(self.cursor));
        output.insert("start_offset".to_string(), json!(self.offset));
        output.insert("end_line".to_string(), json!(self.end.0));
        output.insert("end_offset".to_string(), json!(self.end.1));
        output.insert("total_lines".to_string(), json!(total_lines));
        if let Some((cursor, offset)) = self.next {
            output.insert("next_cursor".to_string(), json!(cursor));
            output.insert("next_offset".to_string(), json!(offset));
        }
        Ok(Value::Object(output))
    }
}

#[cfg(test)]
fn text_page(text: &str, cursor: usize, line_count: usize, offset: usize) -> Result<Value> {
    text_page_with_budget(text, cursor, line_count, offset, MAX_TEXT_OUTPUT_BYTES)
}

#[cfg(test)]
fn text_page_with_budget(
    text: &str,
    cursor: usize,
    line_count: usize,
    offset: usize,
    budget: usize,
) -> Result<Value> {
    let mut page = TextPage::new(cursor, line_count, offset, budget)?;
    page.push(text)?;
    page.finish()
}

fn image_model_text(path: &Path, image_index: usize, image: &Value) -> String {
    let mime = image["mime_type"].as_str().unwrap_or("image/webp");
    let width = image["width"].as_u64().unwrap_or(0);
    let height = image["height"].as_u64().unwrap_or(0);
    format!(
        "read {} (image #{image_index}, {mime}, {width}x{height})",
        path.display()
    )
}

fn model_text(path: &Path, output: &Value) -> String {
    let total = output["total_lines"].as_u64().unwrap_or(0);
    if total == 0 {
        return format!("read {} (empty file)", path.display());
    }
    let start = output["start_line"].as_u64().unwrap_or(1);
    let end = output["end_line"].as_u64().unwrap_or(0);
    let mut text = format!("read {} (lines {start}-{end} of {total}", path.display());
    if let Some(encoding) = output.get("encoding").and_then(Value::as_str) {
        text.push_str(&format!(", {encoding}"));
    }
    text.push_str("):\n");
    text.push_str(output["content"].as_str().unwrap_or(""));
    if let (Some(cursor), Some(offset)) = (
        output.get("next_cursor").and_then(Value::as_u64),
        output.get("next_offset").and_then(Value::as_u64),
    ) {
        text.push_str(&format!("\n[continue: cursor={cursor}, offset={offset}]"));
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn single_args(
        path: impl Into<PathBuf>,
        cursor: usize,
        line_count: usize,
        offset: usize,
    ) -> ReadFileArgs {
        ReadFileArgs {
            files: vec![ReadFileEntry {
                path: path.into(),
                cursor,
                line_count,
                offset,
            }],
        }
    }

    #[test]
    fn pages_text_by_line_count_with_explicit_next_position() {
        let short = text_page("one\ntwo\n", 1, 500, 0).unwrap();
        assert_eq!(
            short,
            json!({
                "content":"one\ntwo",
                "start_line":1,
                "start_offset":0,
                "end_line":2,
                "end_offset":3,
                "total_lines":2,
            })
        );

        let long = (1..=6)
            .map(|line| format!("line {line}"))
            .collect::<Vec<_>>()
            .join("\n");
        let first = text_page(&long, 1, 3, 0).unwrap();
        assert_eq!(first["content"], "line 1\nline 2\nline 3");
        assert_eq!(first["start_line"], 1);
        assert_eq!(first["end_line"], 3);
        assert_eq!(first["next_cursor"], 3);
        assert_eq!(first["next_offset"], 6);

        let next = text_page(&long, 3, 3, 6).unwrap();
        assert_eq!(next["content"], "\nline 4\nline 5");
        assert_eq!(next["next_cursor"], 5);
        assert_eq!(next["next_offset"], 6);
    }

    #[test]
    fn model_text_summarizes_the_page_and_next_position() {
        let long = (1..=6)
            .map(|line| format!("line {line}"))
            .collect::<Vec<_>>()
            .join("\n");
        let first = text_page(&long, 1, 3, 0).unwrap();
        let text = model_text(Path::new("a.txt"), &first);
        assert!(text.starts_with("read a.txt (lines 1-3 of 6):\nline 1\nline 2\nline 3"));
        assert!(text.ends_with("[continue: cursor=3, offset=6]"));

        let last = text_page(&long, 4, 3, 0).unwrap();
        let text = model_text(Path::new("a.txt"), &last);
        assert!(!text.contains("continue"));
        assert_eq!(text, "read a.txt (lines 4-6 of 6):\nline 4\nline 5\nline 6");
    }

    #[test]
    fn reads_the_requested_number_of_lines() {
        let text = (1..=100)
            .map(|line| format!("line {line}"))
            .collect::<Vec<_>>()
            .join("\n");
        let page = text_page(&text, 20, 3, 0).unwrap();
        assert_eq!(page["content"], "line 20\nline 21\nline 22");
        assert_eq!(page["start_line"], 20);
        assert_eq!(page["end_line"], 22);
        assert_eq!(page["end_offset"], 7);
        assert_eq!(page["total_lines"], 100);
    }

    #[test]
    fn byte_budget_is_global_and_pages_a_unicode_line_without_loss() {
        let text = format!("prefix:{}:suffix", "界".repeat(30));
        let mut cursor = 1usize;
        let mut offset = 0usize;
        let mut rebuilt = String::new();
        loop {
            let page = text_page_with_budget(&text, cursor, 500, offset, 19).unwrap();
            let content = page["content"].as_str().unwrap();
            assert!(content.len() <= 19);
            rebuilt.push_str(content);
            let Some(next_cursor) = page.get("next_cursor").and_then(Value::as_u64) else {
                break;
            };
            cursor = next_cursor as usize;
            offset = page["next_offset"].as_u64().unwrap() as usize;
        }
        assert_eq!(rebuilt, text);
    }

    #[test]
    fn starts_at_a_character_offset_and_can_continue_across_lines() {
        let page = text_page_with_budget("alpha\n世界\nomega", 1, 3, 2, 11).unwrap();
        assert_eq!(page["content"], "pha\n世界\n");
        assert_eq!(page["start_line"], 1);
        assert_eq!(page["start_offset"], 2);
        assert_eq!(page["next_cursor"], 3);
        assert_eq!(page["next_offset"], 0);
    }

    #[test]
    fn rejects_offsets_past_the_selected_line() {
        assert!(text_page("short", 1, 1, 6).is_err());
        assert!(text_page("", 1, 1, 1).is_err());
    }

    #[test]
    fn line_count_includes_empty_and_boundary_start_lines() {
        let empty_start = text_page("\none\ntwo", 1, 1, 0).unwrap();
        assert_eq!(empty_start["content"], "\n");
        assert_eq!(empty_start["next_cursor"], 2);
        assert_eq!(empty_start["next_offset"], 0);

        let boundary_start = text_page("one\ntwo\nthree", 1, 2, 3).unwrap();
        assert_eq!(boundary_start["content"], "\ntwo");
        assert_eq!(boundary_start["next_cursor"], 2);
        assert_eq!(boundary_start["next_offset"], 3);
    }

    #[test]
    fn detects_supported_images_by_content() {
        assert_eq!(image_mime_type(b"\x89PNG\r\n\x1a\nrest"), Some("image/png"));
        assert_eq!(image_mime_type(b"GIF89arest"), Some("image/gif"));
        assert_eq!(image_mime_type(b"RIFFxxxxWEBPrest"), Some("image/webp"));
    }

    #[tokio::test]
    async fn images_reject_text_paging_arguments() {
        let directory = tempfile::tempdir().unwrap();
        std::fs::write(
            directory.path().join("image.bin"),
            b"\x89PNG\r\n\x1a\nimage",
        )
        .unwrap();
        let error = execute(
            single_args("image.bin", 1, DEFAULT_READ_FILE_LINES, 1),
            directory.path(),
            true,
        )
        .await
        .err()
        .expect("image offset should fail");
        assert!(error.to_string().contains("offset is only valid"));
    }

    #[tokio::test]
    async fn images_are_normalized_to_webp_in_model_context() {
        let directory = tempfile::tempdir().unwrap();
        let source = image::RgbaImage::from_pixel(2000, 1500, image::Rgba([30, 60, 90, 255]));
        let mut png = Vec::new();
        source
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        std::fs::write(directory.path().join("shot.png"), &png).unwrap();

        let rendered = execute(
            single_args("shot.png", 1, DEFAULT_READ_FILE_LINES, 0),
            directory.path(),
            true,
        )
        .await
        .unwrap();

        assert_eq!(rendered.output["status"], "completed");
        assert_eq!(
            rendered.output["image"]["path"],
            std::fs::canonicalize(directory.path().join("shot.png"))
                .unwrap()
                .to_string_lossy()
                .as_ref()
        );
        assert_eq!(rendered.output["image"]["mime_type"], "image/webp");
        assert_eq!(rendered.output["image"]["resized"], true);
        assert_eq!(rendered.output["image"]["original_width"], 2000);
        assert_eq!(rendered.output["image"]["original_height"], 1500);

        let ContentBlock::Image {
            mime_type, data, ..
        } = &rendered.model_context[0].as_blocks()[0]
        else {
            panic!("expected an image block in model context");
        };
        assert_eq!(mime_type, "image/webp");
        let bytes = base64::engine::general_purpose::STANDARD
            .decode(data)
            .unwrap();
        assert_eq!(&bytes[0..4], b"RIFF");
        assert_eq!(&bytes[8..12], b"WEBP");
    }

    #[tokio::test]
    async fn reads_gbk_text_with_decoded_content_and_encoding() {
        let directory = tempfile::tempdir().unwrap();
        std::fs::write(
            directory.path().join("gbk.txt"),
            b"\xd6\xd0\xce\xc4\xc4\xda\xc8\xdd\r\n\xb5\xda\xb6\xfe\xd0\xd0",
        )
        .unwrap();
        let output = execute(single_args("gbk.txt", 2, 1, 0), directory.path(), false)
            .await
            .unwrap()
            .output;
        assert_eq!(output["content"], "第二行");
        assert_eq!(output["encoding"], "GBK");
    }

    #[test]
    fn stream_decodes_bom_and_legacy_encodings_and_rejects_binary() {
        let root = tempfile::tempdir().unwrap();
        for (bytes, text, encoding) in [
            (
                &b"caf\xe9 \x96 r\xe9sum\xe9"[..],
                "café – résumé",
                "windows-1252",
            ),
            (
                &b"\xff\xfe-N\x87e\x0d\x00\x0a\x00L\x88"[..],
                "中文\n行",
                "UTF-16LE",
            ),
            (&b"\xef\xbb\xbfhello"[..], "hello", "UTF-8"),
        ] {
            let path = root.path().join("encoded.txt");
            std::fs::write(&path, bytes).unwrap();
            let result = read_files(
                single_args(&path, 1, 500, 0),
                root.path(),
                false,
                MAX_BATCH_TEXT_OUTPUT_BYTES,
            )
            .unwrap();
            assert_eq!(result.output["content"], text);
            assert_eq!(result.output["encoding"], encoding);
        }
        let path = root.path().join("binary.bin");
        std::fs::write(&path, b"text\0binary").unwrap();
        let error = read_files(
            single_args(&path, 1, 500, 0),
            root.path(),
            false,
            MAX_BATCH_TEXT_OUTPUT_BYTES,
        )
        .err()
        .unwrap();
        assert!(error.to_string().contains("not recognized text"));
    }

    #[test]
    fn stream_crosses_decoder_and_crlf_boundaries_and_seeks_deep_into_a_long_line() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("large.txt");
        let text = format!(
            "{}\r\n{}🙂\r\ntail\r",
            "x".repeat(TEXT_SCAN_BUFFER_BYTES - 1),
            "界".repeat(TEXT_SCAN_BUFFER_BYTES)
        );
        std::fs::write(&path, &text).unwrap();
        let page = read_files(
            single_args(&path, 2, 500, TEXT_SCAN_BUFFER_BYTES - 2),
            root.path(),
            false,
            MAX_BATCH_TEXT_OUTPUT_BYTES,
        )
        .unwrap();
        assert_eq!(page.output["content"], "界界🙂\ntail\r");
        assert_eq!(page.output["total_lines"], 3);
        assert_eq!(page.output["end_line"], 3);
        assert_eq!(page.output["end_offset"], 5);
        assert!(page.output.get("next_cursor").is_none());
        let page = read_files(
            single_args(&path, 1, 500, 0),
            root.path(),
            false,
            MAX_BATCH_TEXT_OUTPUT_BYTES,
        )
        .unwrap();
        assert_eq!(
            page.output["content"].as_str().unwrap().len(),
            MAX_TEXT_OUTPUT_BYTES
        );
        assert_eq!(page.output["next_cursor"], 1);
        assert_eq!(page.output["next_offset"], MAX_TEXT_OUTPUT_BYTES);
    }

    #[tokio::test]
    async fn batch_reads_mixed_text_images_and_isolates_per_file_errors() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("a.txt"), "alpha\nbeta\ngamma").unwrap();
        std::fs::write(root.path().join("b.txt"), "one\ntwo\nthree").unwrap();
        let mut png = Vec::new();
        image::RgbaImage::from_pixel(16, 12, image::Rgba([10, 20, 30, 255]))
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        std::fs::write(root.path().join("pic.png"), &png).unwrap();

        let result = execute(
            ReadFileArgs {
                files: vec![
                    ReadFileEntry {
                        path: PathBuf::from("a.txt"),
                        cursor: 2,
                        line_count: 1,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("missing.txt"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("pic.png"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("b.txt"),
                        cursor: 1,
                        line_count: 2,
                        offset: 0,
                    },
                ],
            },
            root.path(),
            true,
        )
        .await
        .unwrap();

        assert_eq!(result.output["status"], "partial");
        let files = result.output["files"].as_array().unwrap();
        assert_eq!(files.len(), 4);
        assert_eq!(files[0]["status"], "completed");
        assert_eq!(files[0]["content"], "beta");
        assert_eq!(files[1]["status"], "error");
        assert!(files[1]["error"].as_str().unwrap().contains("missing.txt"));
        assert_eq!(files[2]["status"], "completed");
        assert_eq!(files[2]["image"]["mime_type"], "image/webp");
        assert_eq!(files[3]["status"], "completed");
        assert_eq!(files[3]["content"], "one\ntwo");

        assert_eq!(result.read_paths.len(), 3);
        assert_eq!(result.model_context.len(), 1);
        assert_eq!(result.model_context[0].as_blocks().len(), 1);
        assert!(result.model.contains("beta"));
        assert!(result.model.contains("error "));
        assert!(result.model.contains("image #1, image/webp, 16x12"));
        assert!(result.model.contains("one\ntwo"));
    }

    #[test]
    fn batch_text_budget_truncates_and_defers_remaining_text_while_allowing_images() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("first.txt"), "1234567890").unwrap();
        std::fs::write(root.path().join("second.txt"), "abcdefghij").unwrap();
        std::fs::write(root.path().join("third.txt"), "uvwxyz").unwrap();
        let mut png = Vec::new();
        image::RgbaImage::from_pixel(8, 8, image::Rgba([1, 2, 3, 255]))
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        std::fs::write(root.path().join("img.png"), &png).unwrap();

        let result = read_files(
            ReadFileArgs {
                files: vec![
                    ReadFileEntry {
                        path: PathBuf::from("first.txt"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("second.txt"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("third.txt"),
                        cursor: 2,
                        line_count: 500,
                        offset: 3,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("img.png"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                ],
            },
            root.path(),
            true,
            15,
        )
        .unwrap();

        assert_eq!(result.output["status"], "partial");
        let files = result.output["files"].as_array().unwrap();
        assert_eq!(files[0]["content"], "1234567890");
        assert_eq!(files[1]["content"], "abcde");
        assert_eq!(files[1]["next_cursor"], 1);
        assert_eq!(files[1]["next_offset"], 5);
        assert_eq!(files[2]["status"], "deferred");
        assert_eq!(files[2]["next_cursor"], 2);
        assert_eq!(files[2]["next_offset"], 3);
        assert_eq!(files[3]["status"], "completed");
        assert_eq!(files[3]["image"]["mime_type"], "image/webp");
        assert_eq!(result.read_paths.len(), 3);
        assert_eq!(result.model_context[0].as_blocks().len(), 1);
    }

    #[tokio::test]
    async fn batch_where_every_file_fails_reports_error_status() {
        let root = tempfile::tempdir().unwrap();
        let result = execute(
            ReadFileArgs {
                files: vec![
                    ReadFileEntry {
                        path: PathBuf::from("nope1.txt"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("nope2.txt"),
                        cursor: 1,
                        line_count: 500,
                        offset: 0,
                    },
                ],
            },
            root.path(),
            false,
        )
        .await
        .unwrap();

        assert_eq!(result.output["status"], "error");
        assert!(
            result.output["error"]
                .as_str()
                .unwrap()
                .contains("All 2 files failed")
        );
        assert!(result.read_paths.is_empty());
    }
}
