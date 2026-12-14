#![no_std]
#![no_main]

use {esp_backtrace as _, esp_println as _};
use ossm::{Ossm, OssmMode, SupervisorCell, patterns};

esp_bootloader_esp_idf::esp_app_desc!();

static SUPERVISOR: SupervisorCell<OssmMode> = SupervisorCell::new();

#[esp_rtos::main]
async fn main(spawner: embassy_executor::Spawner) {
    let p = esp_hal::init(esp_hal::Config::default());

    let rmt = esp_hal::rmt::Rmt::new(p.RMT, esp_hal::time::Rate::from_mhz(80))
        .expect("Failed to initialize RMT");

    let config = esp32s3::Config {
        indicator: Some(ossm_esp::indicator::ws2812b::Config {
            channel: rmt.channel0,
            panic_channel: rmt.channel1,
            data: p.GPIO38.into(),
        }),
        motor: esp32s3::MotorConfig {
            uart1: p.UART1,
            uart_tx: p.GPIO10.into(),
            uart_rx: p.GPIO12.into(),
            rs485_de: p.GPIO11.into(),
        },
        wifi: p.WIFI,
        bt: p.BT,
        timg0: p.TIMG0,
        sw_int: p.SW_INTERRUPT,
        cpu_ctrl: p.CPU_CTRL,
    };

    // Start in pattern mode, matching how the firmware behaved before modes.
    Ossm::new(esp32s3::Esp32s3::new(spawner, config))
        .mode(OssmMode::Patterns, patterns)
        .start_in(OssmMode::Patterns)
        .run(&SUPERVISOR)
        .await
}
