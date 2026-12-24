---
name: file_edit
description: Apply structured patches that add, replace, update, move, or delete UTF-8 text files.
---

# Use Cases

Use `file_edit` for deliberate source-code, configuration, documentation, and other text-file changes. A single patch may contain operations for multiple files.

# Input

`file_edit` accepts one `patch` string. Every patch begins with `*** Begin Patch`, ends with `*** End Patch`, and contains one or more file operations.

```text
*** Begin Patch
... file operations ...
*** End Patch
```

# Atomic Operations

## Add File

Write a file, replacing an existing file at the same path. Every content line starts with `+`. An Add File operation with no content lines creates an empty file.

```text
*** Add File: path/to/new.txt
+first line
+second line
```

## Update File

Modify an existing file using one or more ordered hunks.

Complete example without an anchor:

```text
*** Begin Patch
*** Update File: path/to/existing.txt
@@
 fn greet() {
-    println!("hello");
+    println!("hello, world");
 }
*** End Patch
```

Complete example using an anchor:

```text
*** Begin Patch
*** Update File: path/to/existing.txt
@@ impl Greeter {
     fn greet(&self) {
-        println!("hello");
+        println!("hello, world");
     }
*** End Patch
```

`@@ impl Greeter {` finds that anchor and starts matching on the line after it.
Do not repeat the anchor as a context or removed line below the `@@` header. In
the example above, there is intentionally no ` impl Greeter {` line after the
header.

Within an update hunk:

- A space preserves a context line.
- `-` removes a line.
- `+` adds a line.
- `@@` starts a hunk.
- `@@ context` finds an anchor, then matches the hunk after that anchor. Do not repeat the anchor in the hunk body.
- Blank context lines may be completely empty or contain a single leading space. Use `+` or `-` explicitly when adding or removing a blank line. Never list the same existing blank line as context twice: when inserting between two blocks separated by one blank line, keep that blank as context once and write any additional blank line with `+`, or the hunk will require more blank lines than the file has and will not match.
- Hunks are matched in the order written with a forward-only search cursor. List hunks in ascending file order; a hunk targeting text earlier in the file than a previous hunk's match can never match.
- `*** End of File` requires the hunk to match at the end of the file.

## Replace File

Replace every exact, non-overlapping occurrence of a text block in one UTF-8 file. `Expected` is required and the operation fails without writing the file unless the actual match count is identical.

```text
*** Replace File: path/to/existing.txt
*** Expected: 3
@@
-old_function(
+new_function(
```

Every matched-content line starts with `-`, followed by zero or more replacement lines starting with `+`. Removed lines must precede added lines. The matched block must not be empty, `Expected` must be at least 1, and the old and new blocks must differ. Use multiple `Replace File` operations in one patch for explicit cross-file replacement; globs and regular expressions are not supported.

Before using `Replace File`, inspect the current target file and determine the exact number of non-overlapping literal matches. Never guess `Expected`. For a single-line literal, prefer `rg -F -o --count-matches -- "old text" path/to/file`. For multiline content, inspect the relevant text with `read_file` or use `rg -U -F`. The count describes the file state when the operation runs, so account for earlier operations in the same patch that modify the same file; when that is difficult, issue the replacement in a later `file_edit` call.

## Move File

Move an updated file by placing `*** Move to:` immediately after its update header. An existing destination is replaced.

```text
*** Update File: old/path.txt
*** Move to: new/path.txt
@@
-old content
+new content
```

## Delete File

Delete an existing file.

```text
*** Delete File: path/to/obsolete.txt
```

# Results

A successful result lists each changed path and whether it was added, updated, moved, or deleted.

Operations apply in patch order. If an operation fails, earlier operations remain applied and later operations are not applied. The result then reports `summary`, `failed` (operation number, file, and error), and `skipped` (operations that were not applied); `status` is `partial` when some operations applied, or `error` when none did. After a partial failure, re-inspect the affected files and send a follow-up patch with only the missing operations.

A parse error, invalid target, or filesystem error returns an error result for this tool call.

# Notes

- Prefer paths relative to the session working directory.
- Add targets replace existing files. Replace, update, and delete targets must exist.
- Existing text is decoded from a Unicode BOM, strict UTF-8, or a detected legacy encoding such as GBK or Windows-1252 before Update or Replace matching.
- Every file written by Add, Update, Replace, or Move is encoded as UTF-8 without a BOM.
- Updates follow Codex apply-patch text behavior and normally finish with a final newline.
- Hunk matching tries exact text first, then tolerates trailing whitespace, surrounding whitespace, and common Unicode punctuation differences.
- If a hunk reports `Update hunk did not match target file`, first check that hunks are in ascending file order, then compare its "Expected lines:" against the file, blank-line counts included; the search cursor never moves backwards.
- Replace File matching is literal and does not use Update File's fuzzy matching.
- File operations are applied in patch order. If a later operation fails, earlier successful operations remain applied.
- Keep related multi-file changes in one patch when they form one coherent edit.
- Only one `file_edit` call is allowed per assistant response. Combine coherent multi-file changes into one patch; issue unrelated or follow-up patches in later responses.
- File edits from different sessions are serialized by the shared file-edit service. If an edit is rejected because a file changed since your last read, call `read_file` first and merge the latest content.
