#![no_std]

mod activity;
mod ctx;
mod extract;
mod input;
mod mode;
mod ossm_mode;
mod remote;
mod sealed;
mod supervisor;

use ctx::ModeCtx;

pub use activity::{Activity, ActivityObserver};
pub use extract::{
    Extract, Input, LostEvent, Motion, MotionStatus, RemoteLost, StatusLight, Subscriptions,
};
pub use input::{InputKind, InputKinds, Message, PatternInput, Received};
pub use mode::Mode;
pub use ossm_mode::{OssmMode, PatternStatus, pattern_status, patterns, subscribe_pattern_phase};
pub use remote::{Rejected, RemoteHandle, RemoteId, Remotes, Request, Scope};
pub use supervisor::{Entry, ModeKey, ModeList, ModeRunner, Modes, SupervisorCell};
