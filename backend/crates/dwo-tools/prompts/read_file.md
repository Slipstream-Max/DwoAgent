# Read File

- Use `read_file` to inspect text files and PNG, JPEG, GIF, or WebP images. Text is decoded to UTF-8 from a Unicode BOM, strict UTF-8, or a detected legacy encoding such as GBK or Windows-1252.
- Pass `{"files":[{"path":"src/main.rs"}]}` to read a single file from line 1, or list up to 16 entries in `files` to read multiple files (or multiple line ranges) in one call.
- Each entry accepts `path`, optional 1-based starting line `cursor` (default 1), optional 0-based Unicode character `offset` within that line (default 0), and optional `line_count` from 1 through 500 (default 500).
- Text output per file is contiguous and never exceeds 20000 UTF-8 bytes, with an 80000 UTF-8 byte combined text cap per call. If a batch reaches the combined cap, remaining text entries are marked deferred with their `next_cursor` and `next_offset` so you can continue in a subsequent call.
- Individual file errors do not abort the other files in the same `read_file` call.
- Text results contain `content`, `start_line`, `start_offset`, `end_line`, `end_offset`, and `total_lines`. Non-default decoding also returns the detected `encoding`.
- If more text remains, the result also contains `next_cursor` and `next_offset`. Pass both values back unchanged on the next `read_file` call. This works for ordinary line paging and for a single line longer than the byte limit.
- Do not guess a continuation position from `end_line` or from the content length; only use `next_cursor` and `next_offset` when they are present.
- Image results report the normalized size and byte counts. When the selected model supports image input, the tool downscales each image to about 1300x1300 pixels and re-encodes it as lossless WebP before adding it to model context; otherwise the entry returns an error. Do not use shell commands to encode or print it.
