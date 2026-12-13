use core::cell::Cell;

use embassy_sync::blocking_mutex::Mutex;
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;

/// What the running mode is doing, as it shows on the status light.
///
/// The light combines this with what the motor is doing, so a mode only
/// says what the motor can't: that it is getting ready, waiting, or
/// running a pattern that happens to hold still.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Activity {
    /// Nothing beyond what the motor is doing. Also what shows when no
    /// mode has the light.
    #[default]
    Idle,
    /// Getting ready to run, e.g. homing.
    Preparing,
    /// Ready, waiting to be told what to run.
    Ready,
    /// Running, even while the motor holds still.
    Running,
    /// Paused, able to carry on.
    Paused,
}

/// The activity the running mode last showed. Back to
/// [`Activity::Idle`] whenever a mode stops.
pub(crate) struct ActivitySlot(Mutex<CriticalSectionRawMutex, Cell<Activity>>);

impl ActivitySlot {
    pub(crate) const fn new() -> Self {
        Self(Mutex::new(Cell::new(Activity::Idle)))
    }

    pub(crate) fn get(&self) -> Activity {
        self.0.lock(Cell::get)
    }

    pub(crate) fn set(&self, activity: Activity) {
        self.0.lock(|cell| cell.set(activity));
    }
}

/// Reads the running mode's [`Activity`], for the status light.
///
/// Comes from [`ModeRunner::activity_observer`](crate::ModeRunner::activity_observer).
pub struct ActivityObserver(pub(crate) &'static ActivitySlot);

impl ActivityObserver {
    pub fn activity(&self) -> Activity {
        self.0.get()
    }
}
