# SoundMixer

![SoundMixer](docs/soundmixer.png)

A small menu-bar app for macOS that gives every app its own volume, equalizer and output device — like the Sound module in Control Center, but per app. On macOS 26+ the panel is a stack of floating Liquid Glass cards, like Control Center itself.

## Features

- **Per-app volume** from mute up to a **400 % boost** (with a soft limiter so boosted audio doesn't clip harshly)
- **Per-app output device** — e.g. a video call on AirPods while music stays on the speakers
- **10-band equalizer** per app, with presets (Bass Boost, Voice / Podcast, Treble Boost, Loudness)
- **One-click device switching** for the default output and input, plus the system volume
- Apps you haven't touched play exactly as before — only apps you change are rerouted
- **No audio driver, no kernel extension**: built on macOS's Core Audio *process taps*, so it works with the Mac's default Full Security setting
- Native on Apple silicon

## Requirements

- macOS 15 or later (built and tested on macOS 27, Apple silicon)
- The first time you change an app, macOS asks for **Screen & System Audio Recording** permission — that is what lets SoundMixer read an app's audio and play it back at a different volume.

## Build

Needs Xcode (or the Xcode command-line tools) with Swift 6.

```bash
./build.sh
cp -R build/SoundMixer.app /Applications/
```

`build.sh` compiles a release build and produces an ad-hoc signed `build/SoundMixer.app` (no Apple developer account needed).

## How it works

For each app you adjust, SoundMixer creates a private Core Audio **process tap** that mutes the app's original output, and a private aggregate device that plays the tapped audio again — through the app's own gain, EQ (RBJ peaking biquads) and limiter — on the output device you picked. Untouched apps are never tapped.

| File | What it does |
| --- | --- |
| `Sources/SoundMixer/CoreAudio.swift` | Devices, audio processes, grouping helper processes under their app |
| `Sources/SoundMixer/DSP.swift` | Real-time gain / EQ / limiter, and the tap + aggregate device per app |
| `Sources/SoundMixer/App.swift` | Menu-bar icon and the transparent, self-sizing panel under it |
| `Sources/SoundMixer/Mixer.swift` | Settings, persistence, creating and tearing down taps |
| `Sources/SoundMixer/Panel.swift` | The Control Center–style SwiftUI panel (Liquid Glass cards, glass knobs) |
| `Icon/make_icon.swift` | Draws the app icon |

Handy command-line checks (no audio is changed): `SoundMixer --list` prints the devices and audio apps SoundMixer sees.

## Notes

- Safari and other WebKit-based views play audio through a shared WebKit process, so they appear as one row ("Safari & Web Views").
- The UI is currently in Chinese.

## Contact

Questions or ideas? Open an issue, or email wanghuihao1999@gmail.com.

## License

MIT — see [LICENSE](LICENSE).
