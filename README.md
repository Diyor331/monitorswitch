<p align="center">
  <img src="docs/banner.png" alt="Monitor Switch" width="100%">
</p>

<p align="center">
  A tiny macOS menu bar app that switches your monitor between computers over DDC/CI. No reaching for the buttons on the monitor.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-M1%E2%80%93M4-6E40C9" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="SwiftUI">
  <img src="https://img.shields.io/badge/lang-EN%20%7C%20RU-2F81F7" alt="English, Russian">
</p>

<!-- Скриншот панели: положите его в docs/screenshot.png и раскомментируйте
<p align="center"><img src="docs/screenshot.png" width="320"></p>
-->

## Features

- **One click.** Pick a device in the menu bar and the monitor switches to its input.
- **Global hotkey.** `⌃⌥⌘M` cycles through your inputs from anywhere.
- **Auto-detect.** On first launch it asks the monitor which inputs it has and marks the one the Mac is on.
- **Your names and icons.** Label ports as Mac, PC or Console, and hide the ones you don't use.
- **No dependencies.** Talks to the display directly and uses [m1ddc](https://github.com/waydabber/m1ddc) if it's installed.
- **English and Russian.** Follows the system language or lets you pick one.

## Installation

1. Download the repository (**Code → Download ZIP**) and unzip it.
2. Double-click `Install Monitor Switch.command`.
3. If macOS blocks it, go to **System Settings → Privacy & Security** and click **Open Anyway**.

The script builds the app on your Mac, puts it in Applications and creates `Monitor Switch.dmg` for sharing. It needs Apple's Command Line Tools; if they're missing, it offers to install them.

## Switching back from Windows

Once the monitor shows another computer, the Mac usually can't switch it back. Add a hotkey on the Windows side with [ControlMyMonitor](https://www.nirsoft.net/utils/control_my_monitor.html):

```
ControlMyMonitor.exe /SetValue Primary 60 18
```

`18` is the Mac's input (HDMI 2). Common codes: DP 1 = `15`, HDMI 1 = `17`, HDMI 2 = `18`, USB-C = `27`.

## Compatibility

- Apple Silicon Mac, macOS 13 Ventura or later
- A monitor with **DDC/CI** turned on in its menu
- The M1 Mac mini's HDMI port doesn't pass DDC, so connect the monitor over USB-C/Thunderbolt there

## Uninstall

Turn off **Launch at login** in the app, then:

```bash
pkill -x MonitorSwitch; rm -rf "/Applications/Monitor Switch.app"; defaults delete local.monitorswitch
```
