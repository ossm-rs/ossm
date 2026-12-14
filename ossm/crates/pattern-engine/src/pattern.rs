use embassy_futures::select::{self, Either3};
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::watch::Receiver;
use embassy_time::{Duration, Ticker};
use embedded_hal_async::delay::DelayNs;
use ossm::{Cancelled, MotionSender, MotionCommand};

use crate::input::{PatternState, SharedPatternState};
use crate::util::scale;

/// Cap on how often state-driven motion updates are forwarded to the controller.
/// Each forwarded command costs a Ruckig replan;  replans can take 5-15 ms,
/// so an unthrottled flood of state updates starves the 100 Hz motion loop.
/// 250 ms keeps replans to ~4 Hz, well under the 10 ms tick budget while
/// still feeling responsive to slider movement.
const INPUT_UPDATE_THROTTLE: Duration = Duration::from_millis(250);

pub const MIN_SENSATION: f64 = -1.0;
pub const MAX_SENSATION: f64 = 1.0;

/// An async pattern that drives repetitive motion.
///
/// `run()` loops forever, using `?` on each move to propagate cancellation.
/// When a state command (disable, home) cancels the in-flight move,
/// `send().await?` returns `Err(Cancelled)`, which exits the pattern cleanly.
#[allow(async_fn_in_trait)]
pub trait Pattern {
    const NAME: &'static str;
    const DESCRIPTION: &'static str;

    async fn run(&mut self, ctx: &mut PatternCtx<'_, impl DelayNs>) -> Result<(), Cancelled>;
}

pub struct PatternCtx<'m, D: DelayNs> {
    motion: &'m MotionSender,
    state: &'m SharedPatternState,
    state_receiver: Receiver<'m, CriticalSectionRawMutex, PatternState, 1>,
    delay: D,
}

impl<'m, D: DelayNs> PatternCtx<'m, D> {
    pub fn new(
        motion: &'m MotionSender,
        state: &'m SharedPatternState,
        delay: D,
    ) -> Self {
        let state_receiver = state.receiver().expect("Watch receiver slot already taken");
        Self {
            motion,
            state,
            state_receiver,
            delay,
        }
    }

    /// Read the current sensation value (-1.0 to 1.0).
    ///
    /// Re-read at each `.await` point to pick up live changes from BLE/UI.
    pub fn sensation(&self) -> f64 {
        self.state().sensation
    }

    fn state(&self) -> PatternState {
        self.state.try_get().unwrap_or(PatternState::DEFAULT)
    }

    /// Start building a motion command.
    ///
    /// Chain `.position()` to set the target, optionally `.speed()` to override
    /// the velocity multiplier, then `.send().await?` to execute.
    ///
    /// ```ignore
    /// ctx.motion().position(1.0).send().await?;
    /// ctx.motion().position(0.5).speed(0.5).send().await?;
    /// ```
    pub fn motion(&mut self) -> MotionBuilder<'_, 'm, D, NoPosition> {
        MotionBuilder {
            ctx: self,
            position: NoPosition,
            speed_factor: 1.0,
            jerk_factor: 0.5,
            torque: None,
        }
    }

    pub async fn delay_ms(&mut self, ms: u64) {
        self.delay.delay_ms(ms as u32).await;
    }

    /// Map the current sensation (-1.0..1.0) to an output range.
    pub fn scale_sensation(&self, out_min: f64, out_max: f64) -> f64 {
        scale(
            self.sensation(),
            MIN_SENSATION,
            MAX_SENSATION,
            out_min,
            out_max,
        )
    }
}

pub struct NoPosition;

pub struct HasPosition(f64);

/// Builder for a single motion command.
///
/// Created via [`PatternCtx::motion()`]. Call `.position()` before `.send()` -
/// the type system enforces this at compile time.
pub struct MotionBuilder<'a, 'm, D: DelayNs, P> {
    ctx: &'a mut PatternCtx<'m, D>,
    position: P,
    speed_factor: f64,
    jerk_factor: f64,
    torque: Option<f64>,
}

impl<'a, 'm, D: DelayNs, P> MotionBuilder<'a, 'm, D, P> {
    /// Set the velocity as a multiplier of the current speed.
    ///
    /// Default is 1.0 (the full current speed). 0.5 = half speed, max is 1.0.
    pub fn speed(mut self, factor: f64) -> Self {
        self.speed_factor = factor;
        self
    }

    /// Set the jerk
    /// 0.0 = smooth, 1.0 = choppy 
    pub fn jerk(mut self, factor: f64) -> Self {
        self.jerk_factor = factor;
        self
    }

    /// Set the torque limit as a factor between 0.0 and 1.0.
    ///
    /// `None` (the default) uses the motor's default torque.
    pub fn torque(mut self, factor: f64) -> Self {
        self.torque = Some(factor);
        self
    }
}

impl<'a, 'm, D: DelayNs> MotionBuilder<'a, 'm, D, NoPosition> {
    /// Set the target position as a fraction of the stroke range.
    ///
    /// 0.0 = shallowest (`depth - stroke`), 1.0 = deepest (`depth`).
    pub fn position(self, fraction: f64) -> MotionBuilder<'a, 'm, D, HasPosition> {
        MotionBuilder {
            ctx: self.ctx,
            position: HasPosition(fraction),
            speed_factor: self.speed_factor,
            jerk_factor: self.jerk_factor,
            torque: self.torque,
        }
    }
}

fn compute_command(
    state: &PatternState,
    fraction: f64,
    speed_factor: f64,
    jerk_factor: f64,
    torque: Option<f64>,
) -> MotionCommand {
    let stroke = state.stroke.clamp(0.0, state.depth.clamp(0.0,1.0));
    let shallow = (state.depth - stroke).clamp(0.0,1.0);
    let position = shallow + fraction * stroke;
    let speed = state.speed * speed_factor.clamp(0.0, 1.0);
    let jerk = jerk_factor.clamp(0.0, 1.0);
    MotionCommand {
        position,
        speed,
        jerk,
        torque,
    }
}

impl<'a, 'm, D: DelayNs> MotionBuilder<'a, 'm, D, HasPosition> {
    pub async fn send(self) -> Result<(), Cancelled> {
        let fraction = self.position.0.clamp(0.0, 1.0);
        let speed_factor = self.speed_factor;
        let jerk_factor = self.jerk_factor;
        let torque = self.torque;

        let state = self.ctx.state();
        let cmd = compute_command(&state, fraction, speed_factor, jerk_factor, torque);
        self.ctx.motion.begin_motion(cmd);

        let mut move_done = core::pin::pin!(self.ctx.motion.await_motion());
        let mut throttle = Ticker::every(INPUT_UPDATE_THROTTLE);
        let mut pending: Option<PatternState> = None;

        loop {
            match select::select3(
                move_done.as_mut(),
                self.ctx.state_receiver.changed(),
                throttle.next(),
            )
            .await
            {
                Either3::First(result) => return result,
                Either3::Second(new_state) => {
                    pending = Some(new_state);
                }
                Either3::Third(()) => {
                    if let Some(state) = pending.take() {
                        let cmd = compute_command(&state, fraction, speed_factor, jerk_factor, torque);
                        self.ctx.motion.update_motion(cmd);
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Within rounding of `expected`.
    fn assert_near(actual: f64, expected: f64) {
        assert!(
            (actual - expected).abs() < 1e-9,
            "expected {expected}, got {actual}"
        );
    }

    fn state(depth: f64, stroke: f64, speed: f64) -> PatternState {
        PatternState {
            depth,
            stroke,
            speed,
            sensation: 0.0,
        }
    }

    /// Positions are a fraction of the stroke, which ends at `depth`.
    fn position(state: &PatternState, fraction: f64) -> f64 {
        compute_command(state, fraction, 1.0, 0.5, None).position
    }

    #[test]
    fn the_stroke_ends_at_depth() {
        let state = state(0.8, 0.5, 1.0);
        assert_near(position(&state, 0.0), 0.3);
        assert_near(position(&state, 0.5), 0.55);
        assert_near(position(&state, 1.0), 0.8);
    }

    #[test]
    fn the_stroke_is_capped_at_depth() {
        // A stroke longer than the depth would start above the shallowest
        // point, so it is cut to the depth.
        let state = state(0.3, 0.8, 1.0);
        assert_near(position(&state, 0.0), 0.0);
        assert_near(position(&state, 1.0), 0.3);
    }

    #[test]
    fn no_stroke_holds_at_depth() {
        let state = state(0.6, 0.0, 1.0);
        assert_near(position(&state, 0.0), 0.6);
        assert_near(position(&state, 1.0), 0.6);
    }

    #[test]
    fn positions_never_go_deeper_than_depth_or_above_zero() {
        let steps = [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0];
        for depth in steps {
            for stroke in steps {
                for fraction in steps {
                    let state = state(depth, stroke, 1.0);
                    let position = position(&state, fraction);
                    assert!(
                        (0.0..=depth + 1e-9).contains(&position),
                        "depth {depth}, stroke {stroke}, fraction {fraction} -> {position}",
                    );
                }
            }
        }
    }

    #[test]
    fn speed_is_the_state_speed_scaled_by_the_move() {
        let state = state(0.5, 0.5, 0.8);
        assert_near(compute_command(&state, 0.0, 1.0, 0.5, None).speed, 0.8);
        assert_near(compute_command(&state, 0.0, 0.5, 0.5, None).speed, 0.4);
    }

    #[test]
    fn a_move_cannot_go_faster_than_the_state_speed() {
        let state = state(0.5, 0.5, 0.8);
        assert_near(compute_command(&state, 0.0, 2.0, 0.5, None).speed, 0.8);
        assert_near(compute_command(&state, 0.0, -1.0, 0.5, None).speed, 0.0);
    }

    #[test]
    fn jerk_is_clamped() {
        let state = state(0.5, 0.5, 1.0);
        assert_near(compute_command(&state, 0.0, 1.0, 0.3, None).jerk, 0.3);
        assert_near(compute_command(&state, 0.0, 1.0, 1.5, None).jerk, 1.0);
        assert_near(compute_command(&state, 0.0, 1.0, -0.5, None).jerk, 0.0);
    }

    #[test]
    fn torque_passes_through() {
        let state = state(0.5, 0.5, 1.0);
        assert_eq!(compute_command(&state, 0.0, 1.0, 0.5, None).torque, None);
        assert_eq!(
            compute_command(&state, 0.0, 1.0, 0.5, Some(0.4)).torque,
            Some(0.4)
        );
    }
}
