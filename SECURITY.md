# Reporting a security issue

Please use the repository's **Security** tab and select **Report a vulnerability** if private reporting is enabled. If the button is unavailable, ask the maintainer for a private contact channel without sharing technical details publicly.

Include the affected version or commit, operating system, how the client connects to the host, and a minimal reproduction using a disposable project. Explain the impact and which permissions the test needed. Screenshots and logs should use sample accounts and remove real data.

Keep API keys, device and channel credentials, pairing links, WebSocket tokens, environment dumps, chat transcripts, databases and profile folders out of issues and pull requests. If a credential has already been exposed, revoke or rotate it with its provider.

For normal setup and troubleshooting, see [permissions](backend/docs/profile.md), [local IPC](backend/docs/ipc.md) and [remote connections](backend/docs/websocket.md).
