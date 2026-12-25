# URMix

[![Test](https://github.com/srsgores/urmix/actions/workflows/test.yml/badge.svg)](https://github.com/srsgores/urmix/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A native macOS mixer for the Steinberg UR816C. It puts every input, computer channel and output in one window, adds a menu bar
panel, and makes the keyboard volume keys control the interface.

![The mixer window: sources on top, outputs below, and a cable showing which outputs play the selected mix](docs/screenshots/mixer.png)

> [!NOTE]
> This is an unofficial project, not affiliated with or endorsed by Yamaha or Steinberg. It only knows the **UR816C**.
> It changes real output levels, so turn your speakers down the first time you run it.

## Features

- **One window for the whole mixer.** Click an output to see and set what feeds it. Faders can stand upright or lie flat.
- **Live spectrograms** in every meter, with peak hold and a clip light that stays on until you click it.
- **Volume keys.** Main out follows the keyboard's volume and mute keys whenever the interface is the Mac's output. Linked line
  outs keep their own offset from it.
- **Snapshots** of every send, pan, switch, route and output level. ⌘S saves one, ⌘1 to ⌘9 recall them.
- **Undo and redo** for every fader move, switch and recall.
- **Solo** on every input and computer channel, per mix.
- **Speaker layouts per app.** Give a game 5.1, 4.1 or stereo, and the layout and its levels switch when the game starts.
- **MIDI control.** Map knobs, faders and buttons from any controller, with an optional pick-up mode so levels never jump.
- **Levels that come back.** What you last set is restored after a restart, a replug, or dspMixFx starting up.

### Solo and dim

![One channel soloed, with Solo and Dimmed showing in the toolbar](docs/screenshots/solo.png)

### Flat faders

![The same mixer with horizontal faders](docs/screenshots/flat.png)

### Matrix and menu bar

<p>
  <img src="docs/screenshots/matrix.png" width="380" alt="Every source against every mix, and every mix against every output">
  <img src="docs/screenshots/menu.png" width="400" alt="The menu bar panel: volume, mute, dim, snapshots and speaker layout">
</p>

The screenshots are drawn by the app's own views with an invented session.

## Install

You need macOS 26, a UR816C with Yamaha's USB driver installed, and Xcode 26 or later.

```sh
git clone https://github.com/srsgores/urmix.git
cd urmix
./build-app.sh install
```

This builds the app, puts it in `/Applications` and starts it. Without `install`, it only builds `build/URMix.app`.
URMix opens at login by default, because it has to be running to restore your levels. You can switch that off in the menu bar panel.

macOS asks for two kinds of permission:

| Permission | What it is for | Without it |
| --- | --- | --- |
| Accessibility | Volume keys | The keys don't control the interface |
| Microphone and audio capture | Spectrograms | Meters show plain level bars |

Audio is only analysed for display while the mixer window is visible. Nothing is recorded, and the app makes no network connections.

## How it works

The Yamaha driver has a control port that it hides from the normal MIDI device list. URMix finds it through the interface's USB
location and speaks the same SysEx messages as dspMixFx.

- **Remembered levels.** On connecting, URMix waits for the interface (and dspMixFx, if it has just started) to go quiet, then
  restores what you last set. Anything you move in the meantime keeps its new position.
- **Solo** switches the other sources off and back on again. Snapshots and saved levels always ignore it.
- **Changes made elsewhere.** The interface doesn't announce them, so outputs are polled, and so is every send while dspMixFx runs.
- **Two assumptions** are marked `urmix:` in the source: the balance law behind the surround trims, and which computer outputs
  belong to which mix's spectrogram.

## Development

```sh
swift test
```

Tests use a stand-in for the interface, so they never move a real fader. To redraw the screenshots:

```sh
URMIX_RENDER=docs/screenshots swift test --filter RenderTests
```

| File | What it holds |
| --- | --- |
| `Wire.swift`, `ParamTable.swift` | SysEx framing, parameter ids and ranges, the fader law |
| `DeviceLink.swift` | The MIDI connection, behind a protocol so tests can stand in for it |
| `Mixer*.swift` | The interface's state and every way to change it: levels, routing, inserts, solo, undo |
| `ChangeHistory.swift`, `Snapshots.swift` | Undo steps, and named copies of the whole mix |
| `Profiles.swift`, `AppsView.swift` | Speaker layout per app |
| `Live.swift`, `Capture.swift`, `Meter.swift` | Meter levels and spectra, drawn outside SwiftUI to keep them cheap |
| `MidiControl.swift` | External knobs and faders |
| `VolumeKeys.swift`, `VolumeHUD.swift` | Keyboard volume keys and their on-screen display |
| `MixerWindow.swift`, `MixerPage.swift`, `Lane*.swift`, `Controls.swift`, `MatrixView.swift` | The interface |

Issues and pull requests are welcome, especially from people with other UR-C interfaces.

## License

[MIT](LICENSE). Yamaha, Steinberg and dspMixFx are trademarks of their owners.
