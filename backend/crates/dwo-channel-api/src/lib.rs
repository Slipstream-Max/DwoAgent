//! Shared channel interface: neutral types and traits used between the host
//! and concrete channel implementations.
//!
//! `dwo-host` and `dwo-cli` depend on this crate only. The concrete adapters
//! and their platform SDKs live in `dwo-channels` and are wired in through
//! [`ChannelFactory`].

mod noop;
mod traits;
mod types;

pub use noop::{NoopChannelFactory, noop_factory};
pub use traits::{ChannelBundle, ChannelControl, ChannelFactory, ChannelGatewayApi, ChannelHost};
pub use types::{
    BIND_POLL_INTERVAL, ChannelAccount, ChannelBindingProgress, ChannelKind, ChannelLanguage,
    ChannelPollParams, ChannelSessionItem, ChannelSummary, OutputMode, SessionCreateRequest,
    default_channel_config,
};
