# Desktop → Settings → About

The About page uses the existing monochrome brand mark. Installed Windows reads
the installer-written `install.json` `version` (Inno `AppVersion`). Installed
macOS reads `Contents/Resources/dwo-release` (the packaging `VERSION`, without
the `+BUILD_NUMBER` and build ID). A non-installed build can use the existing
explicit `DWO_APP_VERSION` Dart define; no trackable product version is inferred
from the crate, widget, or default Flutter package. Missing or unsupported
version metadata is shown as unknown, without pretending the app is up to date.

## Update check

- Automatic checks start enabled, at first Desktop launch and then on launch
  only when due. Default is weekly; daily and every 30 days are also available.
  Attempts (including network failures and manual checks) set the next interval.
  Startup does not wait for the network. **Check now** works even with automatic
  checks disabled. There are no background retries, polling or auto-installation.
- Configure a full endpoint using `DWO_UPDATE_ENDPOINT` (process environment,
  or `--dart-define=DWO_UPDATE_ENDPOINT=…` if building explicitly). Example local
  value: `http://127.0.0.1:18797/api/v1/releases/latest`. Client adds stable
  channel/platform/arch query parameters. This is a metadata check; it only
  opens the validated download URL in the browser on user action. It does not
  download, verify or run an installer. No production hostname is built in.
- Every actual update check uses a persistent random installation ID from
  Desktop's local `dwo-desktop.json`; the ID is generated on the first check and
  reused thereafter. There is no separate statistics switch. The Cloud service
  stores a SHA-256-derived identifier rather than the raw ID, for deduplication
  by installation and day. No buffered or inferred telemetry or backfill is
  collected.

## Local daemon diagnostics

- **Send crash reports** is off by default and independent of update checks and
  statistics. It only recognizes the local daemon's explicit `daemon.failed`
  structured event (a fatal return from host initialization or its main
  transport path); events before consent are not candidates. Native crashes,
  aborts, signals/forced kills, power loss, recoverable task panic, arbitrary
  “error” messages, unlogged failures, remote daemons and Desktop crashes are
  not claimed to be detected. A log filter or rotation can hide eligible events.
- On Desktop launch, while enabled, look for the most recent eligible failure
  in the preceding 24 hours. Then read the **24 hours ending at that failure**
  from the actual local `logs/dwo.YYYY-MM-DD.jsonl` rolls (never before consent,
  and no records after the failure). The scanner runs off the UI thread and
  checks each record's timestamp. No log level or local retention change
  (default 14 files).
- The preview includes only allowlisted runtime records: e.g. IPC/WebSocket
  failures, model-request outcomes, tool batch timing, compaction and queue lag,
  in addition to daemon lifecycle. Safe fields are the event code, time offset,
  and for selected events coarse elapsed/queue-count buckets or a bounded model
  attempt number. No field is copied as free text; paths, spans, session IDs,
  prompts, chats, tool arguments, terminal output, model/account names,
  credentials and dumps are dropped. The timing and occurrence of allowlisted
  events are themselves limited operational activity metadata, not a transcript.
- This is not a complete log archive. The scanner examines at most the last
  16 MiB per relevant UTC roll and drops partial or oversized lines (64 KiB per
  line). Reports are capped at 385 records and 64 KiB, sampling each hour
  separately so busy periods do not erase the older hours' records. When samples
  or known coverage limits leave records out, the preview calls this out. A
  rotated-away, filtered-out or truncated-away failure cannot be reported.
- The dialog previews the exact JSON. Nothing is uploaded without **Send report**.
  **Discard** marks it handled; closing the dialog leaves it available in About.
  A failed send is not retried automatically; repeated confirmations for the
  same incident use the same random report ID. Disabling drops the pending
  report, and previously accepted reports remain subject to server retention.
  Diagnostic requests never carry the statistics ID or the installed version.
- Set `DWO_DIAGNOSTICS_ENDPOINT` separately (process environment or Dart define),
  e.g. `http://127.0.0.1:18797/api/v1/diagnostics/reports` for the local smoke.
  Production endpoints and download links require HTTPS; HTTP is permitted
  only for loopback. Requests for updates or reports do not follow redirects.
  Unset/invalid destinations are shown in About. If local persistent storage
  is not available, crash-report consent cannot be enabled and update checks
  omit the installation ID rather than using a transient identity.

Implementation: `desktop/lib/features/settings/{data,state,widget}/` (`about_*`,
`diagnostic_slice.dart`, `settings_about.dart`), `desktop/lib/storage/app_paths.dart`,
startup in `desktop/lib/main.dart` / `app.dart`, and the local daemon sender removal
in `backend/crates/dwo-agent`. No daemon RPC is added; remote logs are not read.
