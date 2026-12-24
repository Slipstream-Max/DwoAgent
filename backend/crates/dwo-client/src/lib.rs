//! Unified DWO Native Protocol client: Local IPC (Named Pipe / Unix Domain Socket)
//! and Remote TLS WebSocket, speaking pure JSON-RPC 2.0 with zero ACP wrapper.

pub mod client;
pub mod endpoint;
pub mod local;
pub mod remote;

pub use client::{DwoClient, DwoTarget};
pub use endpoint::{
    endpoint, endpoint_result, ensure_runtime_dir, instance_lock_path, instance_lock_path_result,
    runtime_dir, runtime_dir_result, user_key,
};
pub use local::{InstanceLock, is_daemon_unreachable, request, watch_session};
pub use remote::RemoteConfig;
