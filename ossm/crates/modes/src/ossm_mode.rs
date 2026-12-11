use embassy_futures::select::select;
use embassy_time::Delay;
use pattern_engine::{AnyPattern, PatternEvent, PatternUpdate};

use crate::{Input, Motion, PatternInput, Patterns, Received};

/// Keys for the modes OSSM firmware registers, besides the built-in
/// [`Idle`](crate::ModeKey::Idle).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum OssmMode {
    /// The pattern engine drives the motor from remote commands.
    Patterns,
}

/// Run the built-in patterns from remote commands.
pub async fn patterns(
    motion: Motion<'_>,
    engine: Patterns<'_>,
    remote_input: Input<'_, PatternInput>,
) {
    let forward_remote_input = async {
        loop {
            match remote_input.next().await {
                Received::State(state) => engine.set(state),
                Received::Event { event, .. } => {
                    // The engine zeroes its own speed on stop, but the input
                    // holds the state it is fed from, so zero that too or the
                    // next update would bring the old speed back.
                    if event == PatternEvent::Stop {
                        // 0.0 is valid and cannot fail.
                        let _ = remote_input.update(PatternUpdate::Speed(0.0));
                    }
                    engine.send(event);
                }
            }
        }
    };
    select(
        engine.run(&motion, AnyPattern::all_builtin(), Delay),
        forward_remote_input,
    )
    .await;
}
