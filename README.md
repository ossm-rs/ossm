# OSSM-rs

An alternative firmware for OSSM written in rust.

## Quick Links

- [Why](#why)
- [Supported hardware](#supported-hardware)
- [Installing firmware](#installing-firmware)
- [Status LED colors](#status-led-colors)
- [Safety and disclaimers](#safety-and-disclaimers)
- [Features](#features)
  - [Under the hood](#under-the-hood)
- [Anatomy](#anatomy)
- [Contributing](#contributing)
- [Shoulders of giants](#shoulders-of-giants)

## Why

While the original OSSM firmware does the job, rebuilding in Rust gives us a stronger foundation to grow from:

- **Safety** - Rust's type system and ownership model catch entire classes of bugs at compile time. For a project like this, that matters.
- **Modularity** - The codebase is split into small, focused crates (core library, motor drivers, board support, features) that can be developed and tested independently.
- **Testability** - Trait-based abstractions mean the motion controller, patterns, and drivers can all be tested without real hardware.
- **Portability** - The core library is `no_std` and platform-agnostic. It can target ESP32, other microcontrollers, or even compile to WebAssembly for simulation and tooling in the browser.
- **Telemetry** - Using RS485 for motor communication lets us read back real-time data like position, current draw, voltage, and temperature. This telemetry opens the door to smarter safety checks — detecting stalls, overcurrent, or overheating before they become a problem.

Together, these make the project easier to understand, safer to modify, and more welcoming to contributions from everyone - whether you're writing a new pattern, adding a motor driver, or building a web-based remote.

## Supported hardware

Boards:

- [OSSM-ALT-Edition](https://github.com/jollydodo/OSSM-ALT-Edition) by [@jollydodo](https://github.com/jollydodo).

  A cheap, compact, powerful s3 board with built in 28v USB-PD.

- [OSSM Reference Board](https://github.com/KinkyMakers/OSSM-hardware) (ESP32, step/dir)
  The original OSSM PCB with step/dir motor control and current-sensing homing.

- [Industrial ESP32-S3-RS485-CAN](https://www.waveshare.com/esp32-s3-rs485-can.htm) by WaveShare

- Seeed Studio's Xiao ESP32-S3

  You'll need:
  - [XIAO ESP32-S3](https://www.seeedstudio.com/XIAO-ESP32S3-p-5627.html) MCU
  - [RS384 Breakout board](https://www.seeedstudio.com/RS485-Breakout-Board-for-XIAO-p-6306.html) for the XIAO ESP32-S3
  - A power supply for the motor

Motors:

- 57AIM series motor (RS485/Modbus or step/dir)

## Installing firmware

For now, firmware must be built and flashed manually from source. See [Set up your environment](#set-up-your-environment) for instructions.

For the v1 release, pre-built binaries will be published on each tagged release. Longer term, a web flasher is planned so you can flash directly from your browser without any toolchain setup.

## Status LED colors

On boards with a configured RGB status LED, such as the OSSM Alt Edition, the LED shows a steady color:

| Color | Meaning |
| --- | --- |
| Dim white | Booting — initial indication while the machine is starting up. |
| Blue | Idle — stopped and waiting for a command. |
| Purple | Homing |
| Orange | Stopping — decelerating the machine. |
| Green | Ready, moving, or playing a pattern. |
| Yellow | Paused |
| Red | An error has stopped the machine. Restart it to try again. |
| Blinking red (green on WaveShare) | A known problem has stopped the machine. Count the blinks, then restart it. |

Blinking red (green on WaveShare) LED repeats a group of blinks separated by a longer pause:

| Blinks | Meaning |
| --- | --- |
| 1 | The motor did not respond during startup. Check motor power and wiring, then restart. |
| 2 | The motor was configured for this firmware. Power cycle the motor and the board. |
| 3 | The board could not set up its hardware. Check that the firmware matches the board, then restart. |

On boards with a single-color user LED, such as the Seeed XIAO ESP32S3, the LED stays off during normal operation. It blinks the same codes, and stays on steadily after an error.

## Safety and disclaimers

While every precaution has been taken to make this software as safe as possible, the authors and contributors accept no responsibility or liability for any damage, injury, or harm that may result from the use or misuse of this software. This software is provided "as is", without warranty of any kind, express or implied. Use at your own risk.

## Features

- Smooth, jerk-limited motion profiles for safe predictable operation
- Hardware homing with automatic position reset
- Configurable motion limits (velocity, acceleration, jerk) per machine
- Position clamping to prevent over-travel beyond mechanical bounds
- Pattern engine with live user input (depth, stroke, velocity, sensation)
- 6 built-in patterns: Simple, Deeper, Half'n'Half, Stop'n'Go, Teasing Pounding, and Torque
- Extensible - add custom patterns, motors, or boards by implementing a trait

### Under the hood

- Real-time motion control on a high-priority interrupt executor with fixed time-step updates
- Jerk-limited trajectory planning powered by Ruckig (S-curve acceleration profiles)
- Simple fractional API - positions and velocities expressed as 0.0-1.0, decoupled from machine geometry
- Motion state machine with safe transitions (Disabled → Enabled → Ready → Moving)
- Trait-based hardware abstraction for motors and boards
- Optional motor telemetry (position, speed, current, voltage, temperature)
- Fully async, lock-free architecture built on Embassy channels and signals
- no_std compatible - runs on bare-metal embedded targets like ESP32 and ESP32-S3

## Anatomy

The project is split into several layers, each with a clear responsibility. Here's how they fit together from the top down:

```
┌──────────────────────────────────────────┐
│                Firmware                  │
│   (A platform for each target + modes)   │
├──────────────────────────────────────────┤
│                  Ossm                    │
│    (Runtime: boot order and modes)       │
├───────────────────┬──────────────────────┤
│     Patterns      │     Controller       │
│     (Feature)     │      (Feature)       │
├───────────────────┴──────────────────────┤
│             Motion channels              │
│            (Public Control)              │
├──────────────────────────────────────────┤
│            Motion Controller             │
│      (Trajectory planning + state)       │
├────────────────────┬─────────────────────┤
│       Board        │    Motor Driver     │
│   (Pin/peripheral  │   (Hardware comms,  │
│       setup)       │    e.g. Modbus)     │
└────────────────────┴─────────────────────┘
```

### Ossm (Runtime)

`Ossm` is where firmware starts. A firmware registers the modes the machine can switch between, then hands `Ossm` a `Platform` for its target:

```rust
Ossm::new(Esp32s3::new(spawner, config))
    .mode(OssmMode::Patterns, patterns)
    .start_in(OssmMode::Patterns)
    .run()
    .await
```

`run()` owns the boot order: it sets up the hardware through the platform, starts the motion controller, starts the indicator and remotes, then runs the modes. Each mode is an async function whose arguments are the only capabilities it gets, such as permission to move the motor. An idle mode is always available.

### Motion channels (Public Control)

The motion channels are how features drive the machine. On their own they don't do anything - the `MotionSender` exposes methods like `enable()`, `disable()`, `home()`, `pause()`, `resume()`, `begin_motion()`, `update_motion()`, and `await_motion()` that forward commands over a lock-free channel to the motion controller. It's up to features (like the pattern engine or a controller) to call these methods and drive the machine.

### Motion Controller

The motion controller is the real-time engine that runs on a high-priority interrupt executor. It receives commands from the motion channels, manages a state machine (Disabled → Enabled → Ready → Moving), and uses Ruckig for jerk-limited trajectory planning. Each update cycle it converts the planned trajectory into motor step commands. It also handles mechanical configuration (pulley teeth, belt pitch, travel limits) and motion limits (max velocity, acceleration, jerk).

### Boards

A board crate handles the hardware-specific setup for a particular PCB - initialising UART peripherals, configuring GPIO pins, and providing any wrappers needed by the hardware (such as an RS485 half-duplex driver that toggles a direction-enable pin). The board produces a configured motor instance ready for use by the motion controller.

### Motors

The `Motor` trait defines a hardware-agnostic interface that the motion controller programs against: `enable`, `disable`, `home`, `set_absolute_position`, `set_speed`, etc. Concrete driver crates (e.g. the M57AIM driver) implement this trait using the appropriate protocol - in the case of the 57AIM series, Modbus RTU over UART. Adding support for a new motor means writing a new implementation of the `Motor` trait.

### Firmware

A firmware crate is the final integration point that ties a specific board and motor together into a flashable binary. It implements `Platform` for its target: setting up the board and motor, running the motion controller on a real-time executor, and starting the indicator and radios. Its binaries pick the modes and hand the platform to `Ossm`. Each supported chip gets its own firmware crate.

### Features

Features are optional higher-level capabilities built on top of the core motion control. The pattern engine is the primary feature today - it defines a `Pattern` trait whose implementations describe repeating motion sequences (simple stroking, stop-and-go, teasing/pounding, etc.). Patterns read live user input (depth, stroke, velocity, sensation) and translate it into motion commands via the motion channels. New patterns can be added by implementing the `Pattern` trait. Future features may include user remotes, mobile apps, or video game integrations - all built on top of the same public control layer.

## Contributing

### Set up your environment

#### On a host

1. **Install Rust** via [rustup](https://rustup.rs/). On macOS and Linux, also install [jq](https://jqlang.org/download/) with your package manager. For the web simulator, also have [fnm](https://github.com/Schniz/fnm) or [nvm](https://github.com/nvm-sh/nvm) (the setup script uses it to install the Node version in `.nvmrc`), or install that [Node.js](https://nodejs.org/) version yourself.

2. **Run the setup script** from the repo root. It installs [just](https://github.com/casey/just), [espup](https://github.com/esp-rs/espup), the ESP Rust toolchain (`+esp`) and [espflash](https://github.com/esp-rs/espflash) for the firmware, then the wasm32 target, [wasm-bindgen-cli](https://crates.io/crates/wasm-bindgen-cli), [wasm-opt](https://crates.io/crates/wasm-opt), [pnpm](https://pnpm.io/) and the web simulator's dependencies, and runs `just doctor` to check the result.

   ```sh
   scripts/setup.sh                                               # macOS, Linux
   powershell -ExecutionPolicy Bypass -File scripts\setup.ps1     # Windows
   ```

   It's safe to re-run, and it's also the step-by-step guide: each step is commented, so you can read it and run the steps yourself instead. It installs the Rust tools with [cargo-binstall](https://github.com/cargo-bins/cargo-binstall), which downloads prebuilt binaries rather than compiling them.

   The tools it pins go in `.tools/` inside the repo, so they don't clash with other projects. The `just` recipes and the Nix devshell put `.tools/bin` on PATH; anywhere else, run them as `.tools/bin/espflash`.

   If you use Nix, `nix develop` (or direnv) provides the other tools and tells you when to run the setup script.

   `toolchain-versions.json` pins the tools no ecosystem file covers (and the oldest `just` the justfile works with), and CI, the setup scripts and `just doctor` all read it, so a version changes there and nowhere else.

3. Optionally, enable shell completions for `just` so you can tab-complete recipe names:

   ```sh
   # zsh (add to ~/.zshrc)
   eval "$(just --completions zsh)"

   # bash (add to ~/.bashrc)
   eval "$(just --completions bash)"

   # fish (add to ~/.config/fish/config.fish)
   just --completions fish | source
   ```

4. You should now be able to build and flash. The variant is the first argument; supported variants are `ossm-alt` (ESP32-S3, RS485), `waveshare` (ESP32-S3-RS485-CAN), `seeed-xiao` (XIAO ESP32-S3), and `ossm-reference` (ESP32, step/dir).

   ```sh
   just build ossm-alt        # build only
   just flash ossm-alt        # build + flash + monitor
   just flash seeed-xiao sim  # flash a build with the simulated motor
   ```

#### Configuring rust-analyzer

This project targets multiple architectures (ESP32-S3, ESP32, WASM), each with its own Rust target triple and toolchain settings. Since rust-analyzer can only analyze one target at a time, it needs to be told which one to use - otherwise it defaults to your host platform and will report false errors for embedded or WASM code.

The `just focus` command updates the VS Code and Zed rust-analyzer settings to select a firmware workspace and its features:

```sh
just focus esp32s3
just focus esp32
```

The ESP32-S3 focus enables the RS485 motor and WS2812B status-indicator modules used by the
default OSSM Alt build.

After running this, you may need to restart rust-analyzer (or reload your editor) to pick up the new settings. You only need to re-run it when switching to a different target.

The command regenerates editor settings from their templates. Put persistent customizations in the templates.

#### In a dev container

There's also a dev container, handy for pattern and web simulator work without installing anything on your machine. It runs the same setup script when it's created, so it can build firmware too, but it can't reach the board's USB port: flash from the host. See [So You Want to Add a Pattern](docs/so-you-want-to-add-a-pattern.md#option-1-devcontainer) for how to open it.

The first time the container is created takes a while, because the setup script builds the pinned tools and downloads the ESP toolchain. Those downloads are kept in Docker volumes, so restarting or rebuilding the container reuses them.

## Shoulders of giants

This work would not be possible without the open source community, we thank you. Specifically help from the following made this project possible.

- [@orange_gem](https://github.com/orange-gem/) - Created the original [ossm-rs](https://github.com/orange-gem/ossm-rs) that this project is based on, proving that a Rust implementation of the OSSM firmware was viable.
- [@jollydodo](https://github.com/jollydodo) - Designed the [OSSM Alt Edition](https://github.com/jollydodo/OSSM-ALT-Edition) board that made Rust-based OSSM firmware possible in the first place.
- The R&D team - For pioneering the idea of an open source project like this.
