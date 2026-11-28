<p align="center">
  <img src="icon-512.png" width="200" alt="BatteryNag Icon">
</p>

# BatteryNag

A lightweight macOS menubar app for battery health, charge limiting, live power-flow monitoring, and aggressive low-battery warnings with force-sleep protection.

## Why

macOS only shows a small, easy-to-miss banner at 20% and 10% battery, triggers built-in low-battery sleep at 2–5%, and offers no manual charge-limit slider. BatteryNag gives you full control from the menubar:

- Keep your battery around a custom charge limit (with Sailing Mode hysteresis & hardware discharge via the bundled SMC helper)
- Watch live wattage, power flow, battery temperature, and rolling telemetry graphs
- Get unmistakable low-battery warnings (dialog + voice) and automatic force-sleep before deep discharge

## Features

- **Menubar Popover & Full Dashboard**: Live charge bar (drag or click to set charge limit), real-time power-flow diagram (adapter, battery, system wattage), and rolling sparkline charts
- **Hardware Charge Limit & Sailing Mode**: Stop charging at a configurable limit (20–100%), discharge above the limit, Top Up to 100%, and Sailing Mode hysteresis via an optional privileged SMC helper daemon
- **Heat & Sleep Protection**: Pause charging above a configurable battery temperature, configurable warning and force-sleep thresholds, and spoken text-to-speech alerts
- **Schedules & Shortcuts**: Time-based charging schedules and `batterynag://` URL scheme actions for macOS Shortcuts / automation
- **Energy Monitor**: Track top CPU/energy consumers right inside the dashboard
- **Zero external dependencies**: Pure Swift, SwiftUI, AppKit, IOKit, and a lightweight C SMC helper

## Build

```bash
./build.sh
```

## Install

```bash
rm -rf /Applications/BatteryNag.app && cp -R BatteryNag.app /Applications/
open /Applications/BatteryNag.app
```

To enable hardware SMC charge limiting & discharge (one-time root install):

```bash
sudo ./helper/install-helper.sh
```

## Requirements

- macOS 13.0+
- Apple Silicon (arm64) or Intel (x86_64)
