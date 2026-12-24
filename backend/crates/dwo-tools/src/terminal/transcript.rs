use super::output_buffer::{DEFAULT_MODEL_CAP_BYTES, OutputBuffer, cap_valid_utf8};

// A pathological newline-free producer must not bypass the terminal's memory
// budget. Commit long lines in bounded pieces, like the existing capped log.
const MAX_PENDING_CHARS: usize = 16 * 1024;

/// Plain-text terminal output for model reads. A carriage return moves to the
/// start of the current line and backspace moves one character left; subsequent
/// text overwrites that position instead of appending animation frames to a log.
/// Completed lines remain incremental; a prompt without a newline is readable
/// immediately, and committing it later does not repeat what was already read.
#[derive(Debug, Default)]
pub(super) struct TerminalTranscript {
    output: OutputBuffer,
    line: Vec<char>,
    cursor: usize,
    read_line: String,
    spinner_column: Option<usize>,
}

impl TerminalTranscript {
    pub fn push(&mut self, bytes: &[u8]) {
        for ch in String::from_utf8_lossy(bytes).chars() {
            match ch {
                '\n' => self.commit(true),
                '\r' => self.cursor = 0,
                '\u{8}' => {
                    self.cursor = self.cursor.saturating_sub(1);
                }
                '\t' => self.write(ch),
                ch if ch.is_control() => {}
                ch => self.write(ch),
            }
        }
    }

    fn write(&mut self, ch: char) {
        if let Some(old) = self.line.get_mut(self.cursor) {
            if is_spinner(*old) && is_spinner(ch) && *old != ch {
                self.spinner_column = Some(self.cursor);
            }
            *old = ch;
        } else {
            self.line.push(ch);
        }
        self.cursor += 1;
        if self.line.len() >= MAX_PENDING_CHARS {
            self.commit(false);
        }
    }

    fn current_line(&self) -> String {
        if let Some(column) = self.spinner_column
            && self
                .line
                .get(column)
                .is_some_and(|ch| is_spinner(*ch) || *ch == ' ')
            && self.line[column + 1..].iter().all(|ch| ch.is_whitespace())
        {
            return self.line[..column]
                .iter()
                .collect::<String>()
                .trim_end()
                .to_string();
        }
        self.line.iter().collect()
    }

    fn commit(&mut self, newline: bool) {
        let mut line = self.current_line();
        let read_prefix = if line.starts_with(&self.read_line) {
            self.read_line.len()
        } else {
            0
        };
        if newline {
            line.push('\n');
        }
        self.output.push_read_prefix(line.as_bytes(), read_prefix);
        self.line.clear();
        self.cursor = 0;
        self.read_line.clear();
        self.spinner_column = None;
    }

    pub fn take_unread(&mut self) -> String {
        let mut output = self.output.take_unread();
        let current = self.current_line();
        output.push_str(current.strip_prefix(&self.read_line).unwrap_or(&current));
        self.read_line = current;
        cap_valid_utf8(output, DEFAULT_MODEL_CAP_BYTES)
    }

    pub fn has_unread(&self) -> bool {
        self.output.has_unread() || self.current_line() != self.read_line
    }

    pub fn retained_bytes(&self) -> usize {
        self.output.retained_bytes()
            + self.line.len() * std::mem::size_of::<char>()
            + self.read_line.len()
    }

    pub fn release_finished_storage(&mut self) {
        self.output.clear_read_storage();
        if self.line.is_empty() || self.current_line() == self.read_line {
            self.line = Vec::new();
            self.cursor = 0;
            self.read_line = String::new();
            self.spinner_column = None;
        }
    }

    #[cfg(test)]
    pub fn render_all(&self) -> String {
        let mut output = self.output.render_all();
        output.push_str(&self.current_line());
        cap_valid_utf8(output, DEFAULT_MODEL_CAP_BYTES)
    }
}

fn is_spinner(ch: char) -> bool {
    matches!(ch, '-' | '\\' | '|' | '/') || ('\u{2800}'..='\u{28ff}').contains(&ch)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flutter_spinner_frames_are_not_model_output() {
        let mut transcript = TerminalTranscript::default();
        transcript.push(b"Building Windows application... ");
        for _ in 0..1000 {
            for frame in [b'\\', b'|', b'/', b'-'] {
                transcript.push(&[frame, 8]);
            }
        }
        assert_eq!(transcript.take_unread(), "Building Windows application...");
        for frame in [b'\\', b'|', b'/', b'-'] {
            transcript.push(&[frame, 8]);
            assert!(!transcript.has_unread());
            assert_eq!(transcript.take_unread(), "");
        }
        transcript.push(b" \x08 96.1s\r\nBuilt app.exe\r\n");
        let output = transcript.take_unread();
        assert!(output.contains("96.1s\nBuilt app.exe\n"), "{output:?}");
        assert!(!output.contains('\u{8}'));
        assert!(
            transcript
                .render_all()
                .contains("Building Windows application...")
        );
    }

    #[test]
    fn carriage_return_keeps_latest_progress_and_errors() {
        let mut transcript = TerminalTranscript::default();
        transcript.push(b"Downloading 10%\rDownloading 20%\rDownloading 90%");
        assert_eq!(transcript.take_unread(), "Downloading 90%");
        transcript.push(b"\rDownloading 99%\nERROR: download failed\n");
        assert_eq!(
            transcript.take_unread(),
            "Downloading 99%\nERROR: download failed\n"
        );
    }

    #[test]
    fn prompts_and_later_newlines_remain_incremental() {
        let mut transcript = TerminalTranscript::default();
        transcript.push("请输入名字: ".as_bytes());
        assert_eq!(transcript.take_unread(), "请输入名字: ");
        assert!(!transcript.has_unread());
        transcript.push("张三\r\nnext".as_bytes());
        assert_eq!(transcript.take_unread(), "张三\nnext");
        transcript.push(b" line\n");
        assert_eq!(transcript.take_unread(), " line\n");
        assert_eq!(transcript.render_all(), "请输入名字: 张三\nnext line\n");
    }

    #[test]
    fn ordinary_slashes_dashes_and_unicode_are_preserved() {
        let mut transcript = TerminalTranscript::default();
        transcript.push("path/to/file --flag | other\\path\n中文错\x08字\n".as_bytes());
        assert_eq!(
            transcript.take_unread(),
            "path/to/file --flag | other\\path\n中文字\n"
        );
        // Moving the cursor over a dash is not evidence of an animation.
        transcript.push(b"important-\x08");
        assert_eq!(transcript.take_unread(), "important-");
        transcript.push(b"x\n");
        assert_eq!(transcript.take_unread(), "importantx\n");
    }

    #[test]
    fn huge_newline_free_output_remains_bounded_and_keeps_tail() {
        let mut transcript = TerminalTranscript::default();
        transcript.push(&vec![b'x'; 1_200_000]);
        transcript.push(b"END-MARKER");
        assert!(transcript.line.len() < MAX_PENDING_CHARS);
        let output = transcript.take_unread();
        assert!(output.len() <= DEFAULT_MODEL_CAP_BYTES);
        assert!(output.ends_with("END-MARKER"));
        assert!(output.contains("output omitted"));
    }
}
