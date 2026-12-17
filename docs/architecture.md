# Architecture

Capture is a single Swift executable, packaged as `Capture.app`, that runs as a menu-bar agent (no Dock icon). It builds with SwiftPM from `macos/`; `scripts/build-app` wraps the binary into a signed bundle.

## Layout

```
macos/Sources/capture/
├── Capture.swift            entry point and AppController (menu, shortcut, region, session wiring)
├── RecordingSession.swift   one recording: tracks, health state machines, watchdog, meta.json
├── Audio/                   MicRecorder, SystemAudioRecorder, TrackRecorder, CaptureHealth
├── Transcription/           TranscriptionCoordinator (queue, transcript writer), ParakeetEngine
├── Keyword/                 LiveWhisper, KeywordSpotter, KeywordMatcher
├── Screen/                  RegionFrameBuffer, FrameRing, ShotSaver, ScreenshotWriter,
│                            CaptureLog, CaptureController, LevelMeter
├── Annotate/                AnnotationModel (strokes, store, painter, renderer),
│                            AnnotationController (marks layer), AnnotationToolbar
├── Live/                    LiveAssembler, LiveTrackBuffer, LiveRecognizer, LiveTranscriber,
│                            LiveFeed, LiveCoordinator, LiveTypes
├── Connector/               MCPServer (`capture mcp`), LiveReader
├── Region/                  CaptureRegion, RegionGeometry, RegionPicker,
│                            RecordingHUD, RegionStore
├── Input/Hotkey.swift       global fn + shift shortcut
├── UI/                      MenuBarController, CaptureTheme (shared glass surface), CaptureControls
└── Config.swift, Preferences.swift, Doctor.swift, Install.swift, SessionMeta.swift, Notify.swift
```

## One recording, end to end

```
fn + shift ─▶ RegionPicker ─▶ RecordingSession.start
                                │
   mic ──▶ MicRecorder ─────────┼─▶ mic.caf
            │ sample tap        │
            │                   ├─▶ system.caf  ◀── SystemAudioRecorder
            ▼
   LevelMeter ─▶ RecordingHUD (waveform)
   KeywordSpotter ─▶ LiveWhisper ─▶ KeywordMatcher ─▶ KeywordHit(ms)
                                                          │
   ScreenCaptureKit ─▶ RegionFrameBuffer (5 s ring) ◀─────┘ frame(nearestMs:)
                                                          │
                       ScreenshotWriter ─▶ shots/NNNN.png + captures.json
fn + shift ─▶ stop ─▶ TranscriptionCoordinator ─▶ transcript.json / transcript.md
```

### One clock

Every timestamp is milliseconds on the session's `SessionClock`, derived from mach host time. Audio buffers, screen frames, keyword hits and transcript segments all use it, which is what lets a spoken word select the right frame and lets the transcript place the image.

### Audio

Two independent tracks: the microphone (`me`) and system audio (`them`, a Core Audio process tap, so no virtual device). Two tracks give speaker separation without a diarization model, and CAF needs no finalization, so a crash leaves everything written so far readable.

The microphone path downmixes by hand (`Mixdown`): it sums the first two channels and ignores the rest. `AVAudioConverter` returns silence for a multichannel interface that has no channel layout, and interfaces that append loopback channels would otherwise feed playback into the `me` track.

### Recovery

Audio routes change during a recording (AirPods, a new default device). Each track has a health state machine fed by recorder events and a one-second watchdog. A stalled track is restarted into a new numbered segment (`mic-002.caf`) on the current route; earlier segments are never reopened. `meta.json` records every segment and interruption, and the final status is `complete`, `recovered` or `incomplete`. The menu shows recovering and degraded states, and a notification fires once per failure.

### Keyword to screenshot

1. The microphone's sample tap feeds `KeywordSpotter`, which keeps the last 6 seconds at 16 kHz and re-runs `LiveWhisper` (WhisperKit, `base.en`, word timestamps) every second. A step is skipped if the previous one is still running.
2. `KeywordMatcher` finds whole-word matches. The same utterance appears in several overlapping windows with drifting timestamps, so hits within 1.5 s collapse into one, and `cooldown_seconds` suppresses deliberate repeats.
3. A hit's time selects the nearest frame in `RegionFrameBuffer`, a 2 fps ScreenCaptureKit stream of the region held in memory for 5 seconds. Frame pixels are copied out of the stream's pool; holding the stream's own surfaces starves it after a few frames.
4. `ScreenshotWriter` saves `shots/NNNN.png` and `CaptureLog` appends to `captures.json`. At transcription time the transcript writer places each image between the segments around its timestamp.

Model weights live in `~/Library/Application Support/capture/models`. Model downloads need internet once, then recognition runs on-device.

### Three ways to take a shot

The keyword (above), the camera button in the indicator, and the menu's Take Screenshot all end in `CaptureController.takeShot`. A click asks `RegionFrameBuffer` for the frame nearest *now*; the keyword asks for the frame nearest the moment it was spoken. `ShotSaver`, an actor, then paints any marks onto the frame, writes the PNG, and appends to `captures.json`. PNG encoding stays off the main thread, and two shots asked for at once get consecutive indexes because the actor writes them one at a time. Each `captures.json` entry records `source`, and for a marked shot `annotated` and `clean_file`.

The camera works once the screen stream is up, even while the keyword's speech model is still loading. With `screenshots.voice` off that model is never loaded.

### Annotation

`AnnotationController` owns the marks (`AnnotationStore`, plain value logic) and two windows: a transparent layer exactly over the region, and the tool bar. While annotating, the layer takes the mouse; otherwise it is click-through, and marks already drawn stay visible and go into the next capture.

- **The capture, not the screen, gets the marks.** The screen stream leaves out all of Capture's windows (`SCContentFilter` excludes the application, so windows opened after the stream started are covered too), and `AnnotationRenderer` paints the strokes onto the saved frame. Strokes are in the region's own points (top-left origin), so they land in the same place whatever the display's scale. `StrokePainter` draws both the layer and the saved image, so they match.
- **Never the active app.** The indicator, tool bar and layer are non-activating panels, so clicking them leaves the call app frontmost with its focus. The layer becomes the key window while annotating, which is what lets Esc and undo reach it, and gives the key back by ordering out when annotating ends.
- **A capture clears the marks** (`clearAfterCapture`) and annotating carries on if it was on.
- The indicator is draggable by anything that is not a button; the tool bar follows it, below if there is room and above at the bottom edge (`RegionGeometry.toolbarFrame`).

### Live transcript

```
mic tap ──┐                                                  ┌─▶ live.jsonl  (append-only, seq)
          ├─▶ LiveTrackBuffer (14 s @ 16 kHz, per track) ─▶ LiveRecognizer ─▶ LiveAssembler ─▶ LiveFeed ─┼─▶ live.md
system tap┘      every 2 s while someone speaks                 (Parakeet v2)   (stitch windows)           └─▶ live.partial.json, ../live.json
```

Both recorders take an optional `SampleTap` (a mono mixdown of each buffer, `TapMix`). `LiveTapBox` hands the taps to whichever `LiveTranscriber` is live, so the feed can start or stop mid-recording without touching the recorders.

`LiveAssembler` is the part worth reading: the recognizer re-reads overlapping windows, so the same speech returns with drifting times and its newest words are the least certain. A word is new only if its midpoint is past everything committed; it is committed once it is `holdbackMs` behind the window's edge, or when `silenceCommitMs` of quiet follows the last word; the rest is the uncommitted tail. It is pure, with unit tests on plain word lists. `LiveTrackBuffer` decides when to look again (not while a pass runs, not after 5 s of silence), and keeps short gaps (a route change) in time.

`LiveFeed` is the single writer, so `seq` is a true write order, which is why readers resume by `seq` and not by clock time. Opening a feed on a folder that already has a log carries on from it (events, numbering, `live.md`), and each feed stamps the pointer with its own token so a feed finishing late can't remove its replacement's. At the end, `LiveTranscriber.finish` lets a running pass land and gives the unread tail one more pass before closing.

`LiveRecognizer` loads only the Parakeet copy already on disk and remembers a failure: a call is no time for a 600 MB download or a retry every two seconds. A failure stops the feed and leaves LIVE ✕ up. `LiveCoordinator` runs it for the app: begin and end with a recording or from the menu, a 5 s heartbeat on `live.json`, and the indicator's state.

### Connector

`capture mcp` is a stdio MCP server (`MCPServer`, newline-delimited JSON-RPC, hand-rolled: it needs three methods and no dependency). It only reads the recordings folder through `LiveReader`, so it needs no permissions and works the same live and afterwards. Each request runs on its own task, so `live_wait` (a poll of the log's size every 300 ms) never blocks a ping or a cancellation. A recording is named by its timestamp folder name and nothing else, so a name can't point outside the recordings root, and a screenshot is served only from `shots/NNNN[-clean].png` inside it. Numbers from a client are clamped (JSON can carry `1e999`). A cursor higher than the log's newest line is from another recording and starts over. `live.json` counts as live only while its process exists and it was refreshed in the last 20 s.

### Transcription

`TranscriptionCoordinator` runs a serial queue; the filesystem is the queue (a folder with `meta.json` and no `transcript.json` is pending), so unfinished jobs resume on launch. Each track is transcribed by `ParakeetEngine` (FluidAudio, Parakeet TDT 0.6B v2), shifted by its start offset onto the session clock, and merged. The engine sits behind the `TranscriptionEngine` protocol.

### Interface

- `RegionPicker`: one dimmed window per display; the drag's mouse-up confirms. Coordinates convert from AppKit (bottom-left) to the display's top-left space in `RegionGeometry`.
- `RecordingHUD`: the indicator under the region. `RegionGeometry.hudFrame` centers it 6 points below the selection, clamping to the display’s usable bottom edge when there is no room. It never jumps above the region. Display changes re-anchor the indicator.
- The picker’s helper and recording indicator share dark native vibrancy, glass tint, directional sheen, and continuous corners. No persistent region outline is drawn.
- The indicator is click-through and excluded from screen capture. It reports preparation and screenshot failure separately from audio recording. Reduced transparency / increased contrast use a solid surface; reduced motion uses a level readout instead of scrolling history.
- Each screenshot run owns its own stream and speech model. Stop cancels pending startup; cancellation checks after asynchronous preparation prevent a stale run from publishing a listener. Cleanup releases only that run’s resources.
- The indicator is a draggable, non-activating panel with a pencil and a camera button, and a LIVE badge while the feed runs.
- Region controls are disabled during recording. A remembered selection on a disconnected or resized display is picked again before the next start.

## Permissions and signing

| Permission | Used by |
|---|---|
| Microphone | `MicRecorder`, keyword spotting |
| System Audio Recording | `SystemAudioRecorder` |
| Screen Recording | `RegionFrameBuffer` |
| Accessibility | `Hotkey` (listen-only event tap on modifier changes) |

macOS ties privacy grants to the app and its signature. `scripts/build-app` uses an explicitly provided `CAPTURE_SIGN_IDENTITY` or signs ad hoc. Reuse the identity and installation path, but expect permissions to be per-Mac and potentially requested again. This is local signing, not notarization.

## Testing

```sh
cd macos
swift test
CAPTURE_LIVE_TEST=1 swift test --filter LiveWhisperIntegrationTests   # real model on synthesized speech
```

```sh
CAPTURE_LIVE_TEST=1 swift test --filter LiveTranscriptIntegrationTests   # real Parakeet model on synthesized speech, both tracks
```

Unit tests cover coordinate math, HUD and tool bar placement, the frame ring, screenshot numbering and concurrent saves, level scaling, keyword matching and dedupe, the mic mixdown, session recovery, transcript rendering, stroke geometry and painting onto Retina frames, the live assembler, the audio window and resampler, the live feed's files, and the connector's protocol and every tool.

`./scripts/preview-ui` (repository root) renders the actual HUD at startup, ready, and unavailable states without using the screen or microphone. The output is `build/ui-preview.png`. See [setup.md](setup.md) for installation and manual recording checks.
