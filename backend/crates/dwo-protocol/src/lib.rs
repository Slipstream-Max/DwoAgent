#![doc = include_str!("../README.md")]

pub mod channel;
mod registry;
mod rpc;
pub mod schedule;

pub use channel::{
    BIND_POLL_INTERVAL, ChannelAccount, ChannelBindingProgress, ChannelKind, ChannelSummary,
};

pub use registry::{
    CallerScope, ManagementCapabilities, MethodOperation, MethodSpec, capabilities,
    capabilities_for, is_agent_allowed, is_local_only, is_side_effect_method, method_allowed,
    method_spec,
};
pub use rpc::{
    PromptDirectiveOption, PromptDirectiveOptions, ReasoningOption, RpcError, RpcEvent, RpcRequest,
    RpcResponse, SessionConfig, SessionMode, SessionModelOption, SessionOptions, TypedRpcError,
};
pub use schedule::{
    ScheduleConfig, ScheduleCreator, ScheduleEndedReason, ScheduleEntry, ScheduleEntryStatus,
    ScheduleRun, ScheduleRunStatus, ScheduleStatus, ScheduleTarget, ScheduleWhen,
};
