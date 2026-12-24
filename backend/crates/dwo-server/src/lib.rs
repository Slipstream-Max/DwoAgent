//! Unified DWO Native Protocol server: IPC listener, TLS WebSocket + public
//! tunnel listener, and direct frame-to-Host JSON-RPC 2.0 router.

pub mod ipc;
pub mod router;
pub mod websocket;

pub use router::{MAX_MESSAGE_BYTES, serve, serve_io, serve_io_with_peer, serve_with_peer};

#[cfg(test)]
mod tests;
