use ossm::MotionSender;
use pattern_engine::{PatternRunner, PatternSender};

use crate::Mode;
use crate::activity::{Activity, ActivitySlot};
use crate::remote::Inputs;

/// Owner of every capability a mode can ask for.
///
/// Built by the [`ModeRunner`](crate::ModeRunner) and never handed out;
/// modes reach it only through their extractors.
pub struct ModeCtx {
    pub(crate) motion: MotionSender,
    pub(crate) patterns: PatternRunner,
    pub(crate) pattern_sender: &'static PatternSender,
    pub(crate) inputs: &'static Inputs,
    pub(crate) activity: &'static ActivitySlot,
}

impl ModeCtx {
    pub(crate) fn new(
        motion: MotionSender,
        patterns: PatternRunner,
        pattern_sender: &'static PatternSender,
        inputs: &'static Inputs,
        activity: &'static ActivitySlot,
    ) -> Self {
        Self {
            motion,
            patterns,
            pattern_sender,
            inputs,
            activity,
        }
    }

    /// Run `mode` until it completes, lending it the capabilities it
    /// declared.
    ///
    /// Remotes can only reach the mode with the input kinds its
    /// [`Input`](crate::Input) extractors declare, and only while it runs.
    /// Events queued for an earlier mode are discarded first.
    pub async fn run<Args, M: Mode<Args>>(&self, mode: &M) {
        self.inputs.open(M::SUBSCRIBES);
        let _close = CloseOnDrop(self);
        mode.run(self).await
    }
}

/// When a mode's run ends or is dropped: stops `Inputs` accepting
/// requests, and gives the status light back.
struct CloseOnDrop<'a>(&'a ModeCtx);

impl Drop for CloseOnDrop<'_> {
    fn drop(&mut self) {
        self.0.inputs.close();
        self.0.activity.set(Activity::Idle);
    }
}
