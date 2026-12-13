//! Compose the ESP WS2812B adapter with the portable status runtime.

use embassy_executor::Spawner;
use esp_hal::{
    Blocking,
    rmt::{ChannelCreator, TxChannelCreator},
};
use ossm::motion::MotionObserver;
use ossm_esp::indicator::ws2812b;
use ossm::platform::ActivityObserver;
use status_indicator::{policy::Output, runtime};

pub type StatusOutput = Output<ws2812b::Indicator>;

pub fn build<const RMT_CHANNEL: u8, const PANIC_RMT_CHANNEL: u8>(
    config: Option<ws2812b::Config<'static, RMT_CHANNEL, PANIC_RMT_CHANNEL>>,
) -> Option<StatusOutput>
where
    ChannelCreator<'static, Blocking, RMT_CHANNEL>: TxChannelCreator<'static, Blocking>,
    ChannelCreator<'static, Blocking, PANIC_RMT_CHANNEL>: TxChannelCreator<'static, Blocking>,
{
    match ws2812b::build(config?) {
        Ok(indicator) => Some(runtime::initialize(indicator)),
        Err(error) => {
            log::warn!("Status indicator initialization failed: {:?}", error);
            None
        }
    }
}

pub fn start(
    spawner: &Spawner,
    output: Option<StatusOutput>,
    motion: MotionObserver,
    activity: ActivityObserver,
) {
    if let Some(output) = output {
        if let Err(error) = spawner.spawn(status_task(output, motion, activity)) {
            log::warn!("Status indicator task could not start: {:?}", error);
        }
    }
}

#[embassy_executor::task]
async fn status_task(output: StatusOutput, motion: MotionObserver, activity: ActivityObserver) {
    runtime::run_status(output, motion, activity).await;
}
