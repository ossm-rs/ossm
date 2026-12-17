use core::cell::Cell;

use embassy_futures::select::select4;
use embassy_sync::blocking_mutex::Mutex;
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::pubsub::{self, PubSubChannel, Subscriber};
use embassy_time::Delay;
use pattern_engine::{AnyPattern, EnginePhase, PatternEngine, PatternEvent, PatternState, PatternUpdate};

use crate::{Activity, Input, Motion, PatternInput, Received, RemoteLost, StatusLight};

/// Keys for the modes OSSM firmware registers, besides the built-in
/// [`Idle`](crate::ModeKey::Idle).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum OssmMode {
    /// The pattern engine drives the motor from remote commands.
    Patterns,
}

/// What the patterns mode last reported, for remotes that show it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PatternStatus {
    /// [`EnginePhase::Idle`] whenever the patterns mode isn't running.
    pub phase: EnginePhase,
    /// The values patterns run with, as remotes last set them.
    pub state: PatternState,
}

static STATUS: Mutex<CriticalSectionRawMutex, Cell<PatternStatus>> =
    Mutex::new(Cell::new(PatternStatus {
        phase: EnginePhase::Idle,
        state: PatternState::DEFAULT,
    }));

static PHASES: PubSubChannel<CriticalSectionRawMutex, EnginePhase, 1, 8, 0> = PubSubChannel::new();

/// What the patterns mode last reported.
pub fn pattern_status() -> PatternStatus {
    STATUS.lock(Cell::get)
}

/// Subscribe to changes of [`PatternStatus::phase`], as a cue to re-read
/// [`pattern_status`].
///
/// Returns `Err` if all subscriber slots are in use.
pub fn subscribe_pattern_phase()
-> Result<Subscriber<'static, CriticalSectionRawMutex, EnginePhase, 1, 8, 0>, pubsub::Error> {
    PHASES.subscriber()
}

fn update_pattern_status(update: impl FnOnce(&mut PatternStatus)) {
    let (old, new) = STATUS.lock(|cell| {
        let old = cell.get();
        let mut new = old;
        update(&mut new);
        cell.set(new);
        (old, new)
    });
    if new.phase != old.phase {
        PHASES.immediate_publisher().publish_immediate(new.phase);
    }
}

/// Run the built-in patterns from remote commands.
///
/// The engine is created here and dropped when the mode stops, so each
/// visit starts from scratch: idle, with no events left over.
pub async fn patterns(
    motion: Motion<'_>,
    remote_input: Input<'_, PatternInput>,
    remote_lost: RemoteLost<'_>,
    status_light: StatusLight<'_>,
) {
    let mut engine = PatternEngine::new();
    let (engine_runner, engine_observer, engine_sender) = engine.split();
    // A new engine starts from the defaults; bring it up to date with
    // what remotes have set.
    engine_sender.set(remote_input.state());
    update_pattern_status(|status| status.state = remote_input.state());
    let mut engine_phases = engine_observer
        .subscribe()
        .expect("a new engine has free subscriber slots");
    let _report_idle_on_exit = ReportIdleOnExit;

    let forward_remote_input = async {
        loop {
            match remote_input.next().await {
                Received::State(state) => {
                    engine_sender.set(state);
                    update_pattern_status(|status| status.state = state);
                }
                Received::Event { event, .. } => {
                    // The engine zeroes its own speed on stop, but the input
                    // holds the state it is fed from, so zero that too or the
                    // next update would bring the old speed back.
                    if event == PatternEvent::Stop {
                        // 0.0 is valid and cannot fail.
                        let _ = remote_input.update(PatternUpdate::Speed(0.0));
                        update_pattern_status(|status| status.state = remote_input.state());
                    }
                    engine_sender.send(event);
                }
            }
        }
    };
    // Losing a remote pauses, so the user can pick up where they left off
    // once it reconnects.
    let pause_on_remote_lost = async {
        loop {
            let lost = remote_lost.next().await;
            engine_sender.send(PatternEvent::Pause);
            lost.handled();
        }
    };
    let show_engine_phase = async {
        loop {
            let phase = engine_phases.next_message_pure().await;
            update_pattern_status(|status| status.phase = phase);
            status_light.show(activity_for(phase));
        }
    };
    select4(
        engine_runner.run(&motion, AnyPattern::all_builtin(), Delay),
        forward_remote_input,
        pause_on_remote_lost,
        show_engine_phase,
    )
    .await;
}

/// The engine goes when the mode stops, so its phase goes back to idle.
struct ReportIdleOnExit;

impl Drop for ReportIdleOnExit {
    fn drop(&mut self) {
        update_pattern_status(|status| status.phase = EnginePhase::Idle);
    }
}

fn activity_for(phase: EnginePhase) -> Activity {
    match phase {
        EnginePhase::Idle => Activity::Idle,
        EnginePhase::Homing => Activity::Preparing,
        EnginePhase::Ready => Activity::Ready,
        EnginePhase::Playing(_) => Activity::Running,
        EnginePhase::Paused(_) => Activity::Paused,
    }
}
