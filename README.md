<p align="center"><img src="docs/icon.png" width="112" alt="Capture"></p>

<h1 align="center">Capture</h1>

<p align="center">
Record a meeting, get a transcript, and screenshot what's on screen with a click or a word.<br>
Local-first macOS menu-bar app. Local audio and screenshots, with optional agent access. No video file is saved.
</p>

---

## What it does

- **Records** your microphone and the Mac's system audio as two tracks, and **transcribes both on-device** into a timestamped `me` / `them` transcript.
- **Screenshots on a click or a word.** Pick a region of the screen. While you record, click the **camera** in the indicator, or say **"capture"**, and Capture saves a screenshot of that region at that moment. The transcript embeds each image where you took it.
- **Marks on screen.** Click the **pencil** and draw on the screen: pen, highlighter, arrows, boxes. The next screenshot includes your marks (and keeps a clean copy beside it), then the marks clear and you carry on. The strokes are included in the saved image.
- **Live transcript for agents.** Optional. Capture writes the call as it happens, and `capture mcp` lets Claude, Codex or any MCP client follow it, see your screenshots, and read past recordings. See [live transcript and agents](docs/live.md).
- **Shows it's listening.** A glass indicator sits right under the region with a timer, a live voice waveform, the pencil and camera buttons, and a screenshot count. It never takes focus from your call, and you can drag it out of the way.
- **Keeps one folder per recording**, so a session is easy to hand to a person or an AI agent.

Video is never written to disk. Capture holds only the last few seconds of the region in memory, and saves single frames when you ask.

![Capture indicator preview using synthetic content](docs/ui-preview.png)

## Install

Requires **macOS 15 or later**, an Apple Silicon Mac (recommended), and **Xcode 16 or later / Swift 6** to build. Install Xcode's command-line tools and accept its license before building. Full Xcode is required for the XCTest suite. See [setup and troubleshooting](docs/setup.md) for a complete checklist, including offline preparation.

**Using Codex?** Give it [this repository](https://github.com/Lunar-Park/capture) and paste the following prompt.

> Set up Capture on this Mac. Read AGENTS.md and check prerequisites first. Build with the locked versions, verify the signature and install a new copy in `~/Applications`. Stop before opening it. Leave my other apps, startup settings, recordings and agent connections alone.

For a manual build open Terminal in a fresh checkout or unpacked source folder.

```sh
./scripts/build-app      # builds build/Capture.app
./scripts/install-app    # installs a new copy in ~/Applications
```

Open Capture from your home Applications folder when ready. A camera icon appears in the menu bar. To start it at login:

```sh
~/Applications/Capture.app/Contents/MacOS/capture install --launch-at-login
```

## Use

Recording includes microphone and system audio even if you only want annotated screenshots. Obtain permission from participants first. A marked screenshot also saves a **clean original**. Drawing over private information does not redact that original. Review files before sharing. A configured agent connector may read previous sessions even when live transcription is off.

1. Press **fn + shift** (or choose **Start Recording** from the menu).
2. **Drag a rectangle** over the part of the screen to capture. Releasing the mouse starts the recording. Esc cancels.
3. Talk. Click the **camera** or say **"capture"** whenever you want a screenshot. Click the **pencil** to mark up the screen first: pick a tool and color in the bar that appears, draw, then take the screenshot. Esc finishes annotating.
4. Press **fn + shift** again to stop. The transcript appears after on-device processing finishes. The first use downloads speech models, so run a short test while online first.

### Where recordings go

Everything is saved to `~/Recordings/<yyyy.MM.dd-HHmm>/`:

```
2026.10.29-1118/
├── transcript.md      # read this: timestamped lines with screenshots inline
├── shots/0001.png     # the screenshots (0003-clean.png: the same frame without your marks)
├── captures.json      # when and how each screenshot was taken
├── live.md            # only if live transcript was on: the call as it happened (a draft)
├── transcript.json    # the same transcript as structured segments
├── meta.json          # timing and capture health
└── mic.caf, system.caf
```

See [docs/session-format.md](docs/session-format.md) for the details.

### For AI agents

Point Claude, Codex or any MCP client at `capture mcp` and it can follow a call live, look at your screenshots, and read finished recordings:

```sh
claude mcp add capture -- ~/Applications/Capture.app/Contents/MacOS/capture mcp
```

[Live transcript and agents](docs/live.md) has the setup for each client, the tools, and what to know before using it on a work call. Without a connector, an agent can read a recording's folder: `transcript.md` has the screenshots inline.

## Permissions

macOS asks for these the first time they're needed.

| Permission | Why |
|---|---|
| Microphone | Your side of the conversation, and hearing the keyword |
| System Audio Recording | The other side of the call |
| Screen Recording | Screenshots of the capture region |
| Accessibility | The global fn + shift shortcut |

Keep the app at a stable location and use the same signing identity for rebuilds. The build script signs ad hoc by default and macOS may still require permissions again after transferring the app, changing signatures, or updating the OS. Grants belong to each Mac.

## Configure

All settings are optional, in `~/.config/capture/config.json`:

```json
{
  "recordings_dir": "~/Recordings",
  "screenshots": {
    "keyword": "capture",
    "cooldown_seconds": 3,
    "ask_each_time": true,
    "voice": true
  },
  "live": { "enabled": false },
  "transcription": { "enabled": true, "engine": "parakeet" },
  "mic_voice_processing": false
}
```

| Key | Default | Meaning |
|---|---|---|
| `recordings_dir` | `~/Recordings` | Where recording folders are created |
| `screenshots.keyword` | `capture` | The spoken word that takes a screenshot |
| `screenshots.cooldown_seconds` | `3` | Minimum gap between screenshots |
| `screenshots.ask_each_time` | `true` | Show the region picker at every start; `false` reuses the last region |
| `screenshots.voice` | `true` | Whether the keyword takes a screenshot. `false` skips loading its speech model, so only the camera works (usually what a call wants). The menu's **Voice Trigger** item overrides it |
| `live.enabled` | `false` | Start the live transcript with each recording. The menu's **Live Transcript for Agents** item overrides it |
| `transcription.enabled` | `true` | Set `false` to record only |
| `mic_voice_processing` | `false` | Echo cancellation for the mic; turn on when recording through speakers |
| `on_stop` | none | Runs a shell command with access to the recording folder. Only configure trusted commands you have reviewed. |

## Command line

```sh
~/Applications/Capture.app/Contents/MacOS/capture doctor
~/Applications/Capture.app/Contents/MacOS/capture run --out ~/Meetings
~/Applications/Capture.app/Contents/MacOS/capture mcp          # the agent connector; agents launch it
~/Applications/Capture.app/Contents/MacOS/capture install --launch-at-login
~/Applications/Capture.app/Contents/MacOS/capture install --uninstall
```

Debugging: `kill -USR1 <pid>` toggles recording, and launching with `CAPTURE_DEBUG=1` prints what the keyword listener hears.

## Troubleshooting

| Symptom | Fix |
|---|---|
| fn + shift does nothing | Allow Capture under Privacy & Security → Accessibility. The menu shows `Shortcut: fn + shift` when it's live |
| No screenshots | Allow Screen Recording, then quit and reopen Capture. Check the keyword is audible over music |
| The camera is greyed out | It wakes when the screen stream is up, a moment after the indicator appears. If it stays grey, the indicator says why (usually Screen Recording) |
| The pencil does nothing | It needs the screen stream too. Esc or the check mark in the bar ends annotating; marks you drew stay on screen until a screenshot takes them or you press Clear |
| Mic track is silent | Check System Settings → Sound → Input. Capture follows the system default and mixes an interface's first two channels |
| Transcript is empty | Read `transcribe.log` in the recording folder |
| A dictation app starts too | Check whether the apps share a shortcut |

## How it works

[docs/architecture.md](docs/architecture.md) covers the audio capture, the keyword listener, the frame buffer, and how recordings recover from interruptions.

## Development

```sh
cd macos && swift test           # no recording permissions needed
# From the repository root:
./scripts/preview-ui             # render the real indicator with synthetic values
./scripts/package-source        # export committed source without Git history or local files
```

The [architecture](docs/architecture.md) explains the code; the [setup guide](docs/setup.md) covers installing on another Mac. The optional real-model test is documented there. Source archives also work offline once dependencies are available.

## Credits and license

[MIT license](LICENSE). Original attribution and dependency credits are preserved in [NOTICE.md](NOTICE.md).
