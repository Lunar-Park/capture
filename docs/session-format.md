# Recording format

Each recording is one folder under the recordings root (`~/Recordings` by default, or `recordings_dir` in `~/.config/capture/config.json`), named `yyyy.MM.dd-HHmm`. A second recording in the same minute gets a `-2` suffix. Sort by modification time, not by name, to find the newest.

```
2026.10.29-1118/
├── transcript.md
├── transcript.json
├── captures.json
├── shots/
│   ├── 0001.png
│   ├── 0002.png
│   └── 0002-clean.png
├── live.jsonl           (only if the live transcript was on)
├── live.md
├── meta.json
├── transcribe.log
├── mic.caf
└── system.caf
```

| File | What it is |
|---|---|
| `transcript.md` | The readable transcript. Lines look like `**[0:08] me:** text`. Screenshots are embedded as `![capture 2 · 0:16](shots/0002.png)`, placed after the last line that started before the keyword was spoken |
| `transcript.json` | `{engine, model, created_at, segments: [{speaker, start_ms, end_ms, text}]}`. `speaker` is `me` (microphone) or `them` (system audio) |
| `captures.json` | `[{index, ms, file, source?, annotated?, clean_file?}]`. `ms` is milliseconds from the start of the recording; `file` is relative to the folder. `source` is `click` (the camera button or menu) or `voice` (the keyword). `annotated` is `true` when the image has the user's marks drawn on it, and then `clean_file` names the same frame without them. Recordings from before these fields have only the first three |
| `shots/NNNN.png` | One PNG per screenshot, the capture region at that moment, at the display's native pixel size, with the user's marks if they drew any |
| `shots/NNNN-clean.png` | Only beside a marked screenshot: the same frame without the marks, for reading the text under a highlighter |
| `live.jsonl` | Only if Live Transcript for Agents was on: finished lines of speech and screenshots in the order they were written, one JSON object per line (`seq`, `type`, …). A draft made while the call ran; `transcript.json` is the accurate one. See [live.md](live.md) |
| `live.md` | The same, readable, in clock order |
| `meta.json` | Start and end times, duration, and per-track segments, interruptions and status (`complete`, `recovered`, `incomplete`) |
| `transcribe.log` | Transcription progress and errors |
| `mic.caf`, `system.caf` | Raw audio. Extra segments (`mic-002.caf`) exist only if a track had to restart |

## How a screenshot is chosen

When the keyword is heard, Capture takes the frame closest to the moment the word was spoken, from a rolling buffer of the last few seconds. A click takes the newest frame, at most half a second old. Either way the image is what was on screen at that moment, so the words just before an embedded image describe what the person wanted you to look at.

If they had drawn on the screen first, the image carries those marks (a marked image is captioned `annotated` in `transcript.md`, with the unmarked frame named under it). The marks are painted onto the saved frame, in the same place and size as on screen; the screen recording never contains them.

## Timing

All times are milliseconds on one session clock that starts at zero when recording starts. `captures.json` and `transcript.json` share it, so a screenshot's `ms` can be matched to the transcript segment spanning it.

## States

- **No `transcript.md` yet**: still recording, transcribing, or automatic transcription is disabled. `transcribe.log` has errors if it failed.
- **No `shots/` or `captures.json`**: no keyword was heard, or no region was selected.
- **A folder with no `meta.json`**: the recording was interrupted before it stopped cleanly.
