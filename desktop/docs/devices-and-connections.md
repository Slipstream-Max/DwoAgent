# Devices and connections

- Launch directly into the shell (or first-run Onboarding on a brand-new profile)
  and connect locally. Saved remote defaults do not override local-first startup.
- The sidebar footer shows the active device and opens an upward device picker.
  The picker lists local and saved remote devices, plus Add device and Settings.
- There is no login/logout workflow or separate connection selection page.
- A device switch negotiates capabilities, health and event subscription before
  replacing the active transport. Failed remote attempts leave the active host
  and its events intact and expose Retry on the failed picker entry.
- Local startup reuses the settings shell's light/dark native glass canvas and
  brand backdrop (Windows 11 Acrylic, Windows 10 BlurBehind, macOS native vibrancy,
  or Linux opaque backdrop image), with only the centered brand mark. Glass may
  reveal the blurred desktop, but the mounted shell stays at zero opacity during
  the logo hold. The shell fades in only when the startup layer fades out.
  The bell is black in light mode and white in dark mode;
  the gear ring is a transparent knockout that rotates independently of the bell,
  with one revolution every 4 seconds.
  Once the connection is ready and the glass window is actually visible, hold
  the mark for a further 600 milliseconds. Earlier preparation and connection
  waiting do not consume this hold. Then fade the startup layer over the mounted
  shell over 1 second. Reduced-motion
  settings disable rotation and the fade.
- Read the saved theme, language and local UI preferences into the actual app
  provider container before rendering. Configure native acrylic with the same
  resolved theme, then show the window only after its first themed frame is ready.
  Keep the native window cloaked while showing and reapplying acrylic, flush the
  compositor, then uncloak without a native startup transition. The runner must
  not independently show the window on the first Flutter frame.
  Never briefly display the system theme before applying an explicit saved theme.
- A 10-second startup deadline exposes a timeout title, Retry and Logs. Explicit
  connection errors appear immediately. Timeout invalidates the pending attempt
  so retry works and late results cannot replace the new connection. Native window
  controls remain accessible; recovery keeps the chat surface offstage.
- First-run onboarding (`onboarding_page.dart`): when `onboarding.json` /
  `dwo onboard status` reports incomplete on a fresh installation, the centered
  mark transitions into a two-step setup flow (built-in Provider + default model,
  then optional Channel pairing) before fading into the shell.
- Settings > Devices & connections contains three cards:
  1. **Local lifecycle** (active only on the local connection): daemon autostart
     at login, Windows idle power policy ("never turn off display/sleep",
     restored cleanly when disabled), and "Quit DwoAgent" (clean shutdown of
     both desktop and local daemon).
  2. **Remote WebSocket**: single unified listener (`enabled`, `local`/`lan`
     mode, `port`, copyable URLs, masked/copyable Token, and Token reset).
     Both enabling/disabling and switching to `lan` require explicit countdown
     confirmation.
  3. **Device connections**: locally saved remote connection profiles (`ws://`
     or `wss://`, authenticated via `Authorization: Bearer <token>`) with
     credentials stored in OS secure storage (`flutter_secure_storage`, backed
     by Dart FFI + Windows DPAPI on Windows ARM64/x64 without native ATL C++).
- WebSocket settings always show Enable. IP mode, port, copyable URLs and token
  are shown only while enabled. Both enabling and disabling require explicit
  confirmation after a five-second countdown. LAN mode retains its own warning.
- LAN URLs for the local backend use local IPv4 interfaces. A remote backend uses
  its saved reachable endpoint (which may be a TLS proxy), never this client's
  network interface addresses. Loopback mode refers to the connected backend.
- Active/pending devices cannot be deleted. Existing default flags remain readable
  for storage compatibility but no longer appear in the UI or affect startup.
