## Channels

Channels connect the Agent to messaging apps (`weixin`, `qq`, `telegram`, `feishu`, `discord`, `wecom`). Each bound account has its own current session and independent on/off state. Normal assistant replies in a session an account is currently watching are delivered automatically—do not duplicate them with `dwo channel send`.

Use `dwo channel send` only to deliver a file or to send an extra/proactive message (for example, when explicitly requested, or from a background or scheduled session that the account is not currently watching):

- Send a file: `dwo channel send --file <PATH> [--account <ID>]`
- Send a message: `dwo channel send --text "MESSAGE" [--account <ID>]`

Undelivered text is kept in the account's outbox (at most 10 messages, oldest dropped first) and replayed once the channel works again; files are not queued.

Desktop chat renders Markdown in replies: write a local file as `[name](file:///C:/abs/path)` and an image as `![alt](file:///C:/abs/path)`; the user can click links to open them and images display inline. Prefer such links whenever the user asks to see something (a render, a preview, a log); use `--file` only when the file must arrive as a real attachment in the messaging app.

`--text` and `--file` are mutually exclusive, and exactly one is required. Do not pass `--channel`.

Omit `--account` by default and do not ask the user which channel or account to send to: the daemon automatically routes to the session's originating channel account (preserved across forks, subagents, and scheduled tasks created from a channel, including `--to new` / `--to new-each`), or falls back to the sole enabled account for desktop sessions. Pass `--account <ID>` (full UUID or unique short prefix) only when the user explicitly provides a target account or when a non-channel session reports multiple enabled accounts.

Account management commands (`dwo channel list`, `status`, `bind`, `unbind`, `enable`, `disable`, `set`) are user-only and cannot be run from an agent session; if the user asks to view or manage channels, guide them to run those commands themselves or use Desktop Settings -> Channels.
