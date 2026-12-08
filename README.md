# dji-mic-buttons

Use the buttons of a **DJI Mic Mini** (paired directly to a Mac over Bluetooth) to control dictation, while the DJI stays your microphone.

| Button | Action |
|---|---|
| Link, short press | Start dictation (holds the right Option key) |
| Link, press again | Stop dictation (releases Option) |
| Power, short press | Enter, for example to send a message. Only when no dictation runs. |

Built for the dictation app Hex, which dictates while Option is held. Any app with a hold-to-talk key and a microphone picker works the same way.

## Why it needs BlackHole

The DJI Mic Mini sends audio to a Mac in one of two ways:

| Way | Audio | Buttons |
|---|---|---|
| As a Bluetooth headset microphone (what macOS uses by default) | yes | **no**: the mic stops sending button events while the headset audio link runs |
| As a data stream (Bluetooth serial port, channel 12) | yes, LC3-encoded | **yes** |

dji-mic-buttons reads the data stream. It decodes the audio and plays it into [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole), a free virtual audio device. Your dictation app records from "BlackHole 2ch" and hears the DJI. Because no app opens the DJI as a headset, the buttons keep working.

```
DJI Mic Mini ──Bluetooth, channel 12──► dji-mic-buttons
                                        ├─ audio (LC3) → decode, +20 dB → BlackHole 2ch → dictation app
                                        ├─ Link        → hold / release right Option
                                        └─ Power       → Enter
```

Keep your app on "BlackHole 2ch" at all times. If the DJI is off, out of range or busy, the tool feeds BlackHole from the Mac's built-in microphone whenever an app records from BlackHole (hold-to-talk, hands-free lock, meeting recorders), so dictation still works without touching any setting.

No virtual device? `dji-mic-buttons --hex` records between two Link presses, transcribes with `hex transcribe` and pastes the text. You lose Hex's live overlay, output steps and history.

## Install (app)

1. Download `DJI-Mic-Buttons.zip` from [Releases](https://github.com/frickadelle/dji-mic-buttons/releases/latest), or build it yourself with `./build-app.sh` (needs `brew install lc3`).
2. Unzip, move **DJI Mic Buttons** to Applications and open it. The app is not notarized: if macOS blocks it, go to System Settings › Privacy & Security and click "Open Anyway".
3. The window shows every step with a button: pair the DJI, install BlackHole, allow Accessibility. Click the key your dictation app listens to (fn, control, option or command). Set its microphone to "System Default" or "BlackHole 2ch".
4. Turn on "Open at login".

The app sets the macOS default microphone to BlackHole, so apps on "System Default" need no change.

## Install (command line only)

Needs macOS on Apple silicon, [Homebrew](https://brew.sh), Xcode command line tools, and the DJI Mic Mini transmitter paired in System Settings > Bluetooth.

```sh
./install.sh
```

The script installs `liblc3` and `blackhole-2ch` (asks for your password), builds the tool, starts it at login, and sets Hex to record from BlackHole with sounds off. Then allow two permissions in System Settings > Privacy & Security:

1. **Bluetooth**: allow "dji-mic-buttons" when macOS asks.
2. **Accessibility**: add `~/Library/Application Support/dji-mic-buttons/dji-mic-buttons` (it presses keys).

Restart it once after that:

```sh
launchctl kickstart -k gui/$(id -u)/com.github.dji-mic-buttons
```

### Other dictation apps

Any app with a microphone picker and a hold-to-talk key works. Set its microphone to "BlackHole 2ch", turn off its start/stop sounds, and tell the tool which key to hold:

| App | Hold key (default) | Install |
|---|---|---|
| Hex | Option | `./install.sh` |
| Wispr Flow | Fn | `./install.sh --key fn` |
| FluidVoice | Fn | `./install.sh --key fn` |
| Meeting recorders (Granola, Zoom, …) | none needed | set their microphone to "BlackHole 2ch" |

`--key` accepts `option`, `fn`, `control` and `command` (right-hand keys). With `fn`, set System Settings > Keyboard > "Press 🌐 key to" to "Do Nothing", or macOS reacts to it too.

Other apps (Zoom, Meet, …): select "BlackHole 2ch" as microphone. To make it the default for every app, pick it in System Settings > Sound > Input.

## Rules that keep the buttons alive

- **No app may use the DJI directly**, neither as microphone nor as speaker. That opens the headset link and the buttons go silent until it closes. The tool moves the system output off the DJI automatically; set microphones to BlackHole yourself.
- **Turn off start/stop sounds** in your dictation app if they play through the DJI.
- If the stream stops for 45 s, the tool reconnects the mic by itself. The tool also keeps the macOS default input and output off the DJI.

## Troubleshooting

```sh
tail -f ~/Library/Application\ Support/dji-mic-buttons/dji-mic-buttons.log
```

| Log line | Meaning |
|---|---|
| `button stream on` | Buttons are live |
| `button stream off (is an app using the DJI as microphone?)` | Some app opened the DJI as headset. Close it or switch it to BlackHole. |
| `no paired DJI Mic Mini found` | Pair the transmitter first, or pass `--mic AA-BB-CC-DD-EE-FF` |
| `no audio device named BlackHole 2ch` | BlackHole is not installed or not loaded (`sudo killall coreaudiod`) |
| Nothing happens on key presses | Accessibility permission is missing, or was reset after a rebuild |

Options: `--enter-with command|shift|option|control` (modifier for the Power Enter), `--device NAME` (virtual device, default `BlackHole 2ch`), `--gain DB` (default 20), `--hex`, `--mic ADDRESS`, `--dry` (log only, no key presses), `--selftest FILE`.

## Build and test

```sh
./build.sh   # builds and runs the parser self-test on Tests/stream-idle.bin (audio payload zeroed)
```

Tested with one DJI Mic Mini transmitter, firmware 02.03.17, macOS 27, Hex. The tool only listens to the mic; it never sends commands to it.

## Credits

- Status message format and CRC: [jtc268/dji-mic-mini-action-button](https://github.com/jtc268/dji-mic-mini-action-button) (MIT)
- Audio frame layout (LC3, 48 kHz, 5 ms, 111 bytes): [w1ne/stereo-bridge](https://github.com/w1ne/stereo-bridge)
- LC3 decoder: [google/liblc3](https://github.com/google/liblc3)
- Virtual device: [BlackHole](https://github.com/ExistentialAudio/BlackHole)

Not affiliated with DJI.
