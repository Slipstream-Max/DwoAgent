#[derive(Debug, Clone, Copy, Default)]
enum AnsiState {
    #[default]
    Ground,
    Escape,
    EscapeIntermediate,
    Csi,
    Osc,
    OscEscape,
}

#[derive(Debug, Default)]
pub(crate) struct PipelineOutput {
    /// Plain text for model reads and persisted transcripts.
    pub model: Vec<u8>,
    /// Styling-free bytes for terminal UIs. Cursor and erase controls survive
    /// so in-place progress redraws can be replayed instead of appended.
    pub display: Vec<u8>,
}

#[derive(Debug, Default)]
pub(crate) struct OutputPipeline {
    ansi: AnsiStripper,
    utf8_pending: Vec<u8>,
    display_pending: Vec<u8>,
    has_visible_output: bool,
}

impl OutputPipeline {
    pub fn process(&mut self, bytes: &[u8]) -> PipelineOutput {
        let Stripped { text, display } = self.ansi.strip(bytes);
        self.utf8_pending.extend(text);
        self.display_pending.extend(display);
        let model = drain_complete(&mut self.utf8_pending);
        let display = drain_complete(&mut self.display_pending);
        if !self.has_visible_output && model.iter().all(|byte| byte.is_ascii_whitespace()) {
            return PipelineOutput::default();
        }
        if model.iter().any(|byte| !byte.is_ascii_whitespace()) {
            self.has_visible_output = true;
        }
        PipelineOutput { model, display }
    }

    pub fn finish(&mut self) -> PipelineOutput {
        self.ansi.reset();
        let model = std::mem::take(&mut self.utf8_pending);
        let display = std::mem::take(&mut self.display_pending);
        if model.is_empty() && display.is_empty() {
            return PipelineOutput::default();
        }
        if !self.has_visible_output && model.iter().all(|byte| byte.is_ascii_whitespace()) {
            return PipelineOutput::default();
        }
        self.has_visible_output = true;
        PipelineOutput { model, display }
    }
}

/// Drain the complete UTF-8 prefix so a split code point waits for the next
/// chunk. Escape sequences are ASCII and are never held back here.
fn drain_complete(pending: &mut Vec<u8>) -> Vec<u8> {
    let complete = complete_utf8_prefix_len(pending);
    pending.drain(..complete).collect()
}

#[derive(Debug, Default)]
struct Stripped {
    text: Vec<u8>,
    display: Vec<u8>,
}

#[derive(Debug, Default)]
struct AnsiStripper {
    state: AnsiState,
    csi: Vec<u8>,
}

impl AnsiStripper {
    fn strip(&mut self, bytes: &[u8]) -> Stripped {
        let mut clean = Stripped {
            text: Vec::with_capacity(bytes.len()),
            display: Vec::with_capacity(bytes.len()),
        };
        for &byte in bytes {
            self.state = match self.state {
                AnsiState::Ground if byte == 0x1b => AnsiState::Escape,
                AnsiState::Ground => {
                    clean.text.push(byte);
                    clean.display.push(byte);
                    AnsiState::Ground
                }
                AnsiState::Escape => {
                    self.csi.clear();
                    escape_state(byte)
                }
                AnsiState::EscapeIntermediate if (0x20..=0x2f).contains(&byte) => {
                    AnsiState::EscapeIntermediate
                }
                AnsiState::EscapeIntermediate => AnsiState::Ground,
                AnsiState::Csi if byte == 0x1b => AnsiState::Escape,
                AnsiState::Csi if (0x40..=0x7e).contains(&byte) => {
                    self.apply_csi(byte, &mut clean);
                    self.csi.clear();
                    AnsiState::Ground
                }
                AnsiState::Csi => {
                    if self.csi.len() < 32 {
                        self.csi.push(byte);
                    }
                    AnsiState::Csi
                }
                AnsiState::Osc if byte == 0x07 => AnsiState::Ground,
                AnsiState::Osc if byte == 0x1b => AnsiState::OscEscape,
                AnsiState::Osc => AnsiState::Osc,
                AnsiState::OscEscape if byte == b'\\' => AnsiState::Ground,
                AnsiState::OscEscape => escape_state(byte),
            };
        }
        clean
    }

    fn apply_csi(&self, final_byte: u8, clean: &mut Stripped) {
        let numeric = self
            .csi
            .iter()
            .all(|byte| byte.is_ascii_digit() || *byte == b';');
        // Colour, private modes and absolute addressing stay stripped. The
        // relative cursor/erase subset is the vocabulary progress bars use to
        // repaint their live block, so keep it for the display renderer.
        if numeric
            && matches!(
                final_byte,
                b'A' | b'B' | b'C' | b'D' | b'E' | b'F' | b'G' | b'J' | b'K'
            )
        {
            clean.display.extend_from_slice(b"\x1b[");
            clean.display.extend_from_slice(&self.csi);
            clean.display.push(final_byte);
        }
        match final_byte {
            // ConPTY can translate backspace into cursor-left. Keep its
            // meaning for both model line editing and plain-text UIs.
            b'D' if self.csi.iter().all(u8::is_ascii_digit) => {
                let count = std::str::from_utf8(&self.csi)
                    .ok()
                    .and_then(|text| text.parse::<usize>().ok())
                    .unwrap_or(1)
                    .clamp(1, 4096);
                clean.text.extend(std::iter::repeat_n(8, count));
            }
            b'G' if self.csi.is_empty() || self.csi == b"1" => clean.text.push(b'\r'),
            _ => {}
        }
    }

    fn reset(&mut self) {
        self.state = AnsiState::Ground;
        self.csi.clear();
    }
}

fn escape_state(byte: u8) -> AnsiState {
    match byte {
        b'[' => AnsiState::Csi,
        b']' => AnsiState::Osc,
        0x20..=0x2f => AnsiState::EscapeIntermediate,
        _ => AnsiState::Ground,
    }
}

fn complete_utf8_prefix_len(bytes: &[u8]) -> usize {
    let mut checked = 0;
    while checked < bytes.len() {
        match std::str::from_utf8(&bytes[checked..]) {
            Ok(_) => return bytes.len(),
            Err(error) => {
                let invalid_at = checked + error.valid_up_to();
                let Some(error_len) = error.error_len() else {
                    return invalid_at;
                };
                checked = invalid_at + error_len;
            }
        }
    }
    bytes.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn model(pipeline: &mut OutputPipeline, bytes: &[u8]) -> Vec<u8> {
        pipeline.process(bytes).model
    }

    #[test]
    fn preserves_utf8_split_across_chunks() {
        let mut pipeline = OutputPipeline::default();
        assert_eq!(model(&mut pipeline, &[0xe4, 0xb8]), b"");
        assert_eq!(model(&mut pipeline, &[0xad]), "中".as_bytes());
    }

    #[test]
    fn strips_ansi_split_across_chunks() {
        let mut pipeline = OutputPipeline::default();
        let mut output = model(&mut pipeline, b"hello\x1b[3");
        output.extend(model(&mut pipeline, b"1mred\x1b[0m"));
        assert_eq!(output, b"hellored");
    }

    #[test]
    fn preserves_split_conpty_cursor_left_and_line_start() {
        let mut pipeline = OutputPipeline::default();
        assert_eq!(model(&mut pipeline, b"progress \x1b["), b"progress ");
        assert_eq!(model(&mut pipeline, b"D|\x1b[2"), b"\x08|");
        assert_eq!(model(&mut pipeline, b"D/\x1b[1Gdone"), b"\x08\x08/\rdone");
        assert_eq!(model(&mut pipeline, b"\x1b[Gnext"), b"\rnext");
    }

    #[test]
    fn cursor_movement_is_bounded_and_other_csi_stays_stripped() {
        let mut pipeline = OutputPipeline::default();
        let output = model(&mut pipeline, b"start\x1b[5000Dend");
        assert_eq!(output.len(), 5 + 4096 + 3);
        assert!(output[5..4101].iter().all(|byte| *byte == 8));
        assert_eq!(
            model(&mut pipeline, b"\x1b[?1D\x1b[31merror\x1b[0m"),
            b"error"
        );
    }

    #[test]
    fn drops_only_initial_whitespace() {
        let mut pipeline = OutputPipeline::default();
        let leading = pipeline.process(b"\r\n");
        assert!(leading.model.is_empty());
        assert!(leading.display.is_empty());
        assert_eq!(model(&mut pipeline, b"first"), b"first");
        assert_eq!(model(&mut pipeline, b"\r\n"), b"\r\n");
    }

    #[test]
    fn display_keeps_progress_redraw_controls() {
        let mut pipeline = OutputPipeline::default();
        let first = pipeline.process(b"one\ntwo\n\x1b[2");
        let second = pipeline.process(b"A\x1b[2Kone-new\n\x1b[2Ktwo-new");
        let mut display = first.display;
        display.extend(second.display);
        assert_eq!(display, b"one\ntwo\n\x1b[2A\x1b[2Kone-new\n\x1b[2Ktwo-new");
        assert_eq!(second.model, b"one-new\ntwo-new");
    }

    #[test]
    fn display_drops_styling_private_modes_and_titles() {
        let mut pipeline = OutputPipeline::default();
        let output = pipeline.process(b"\x1b[?25l\x1b[31mred\x1b[0m\x1b]0;title\x07!");
        assert_eq!(output.model, b"red!");
        assert_eq!(output.display, b"red!");
    }

    #[test]
    fn finish_flushes_pending_bytes_once() {
        let mut pipeline = OutputPipeline::default();
        assert_eq!(model(&mut pipeline, b"done"), b"done");
        let output = pipeline.process(&[0xe4, 0xb8]);
        assert!(output.model.is_empty());
        assert!(output.display.is_empty());
        let trailing = pipeline.finish();
        assert_eq!(trailing.model, [0xe4, 0xb8]);
        assert_eq!(trailing.display, [0xe4, 0xb8]);
        let empty = pipeline.finish();
        assert!(empty.model.is_empty());
        assert!(empty.display.is_empty());
    }
}
