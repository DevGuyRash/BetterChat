//! BetterChat's optional relay companion.
pub mod credentials;
mod exchange;
mod policy;
pub mod providers;
mod relay;
pub mod service;
pub mod state;
pub mod wire;
pub use relay::{Capabilities, ControllerBinding, Status};
mod core;
pub use core::Core;

#[cfg(test)]
#[path = "../tests/support/blocked_commit.rs"]
mod blocked_commit;
