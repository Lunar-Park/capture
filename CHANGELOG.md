# Changelog

## Unreleased

For work calls:

- **Click to capture.** The camera in the recording indicator takes a screenshot, so saying "capture" is optional. The menu has Take Screenshot too. The camera works as soon as the screen stream is up, without waiting for the keyword's speech model.
- **Annotate.** The pencil in the indicator turns the screen into a drawing surface over the capture region: pen, highlighter, arrow, box, four colors, undo, clear (Esc finishes). The next screenshot, by click or by voice, includes your marks and keeps the unmarked frame beside it as `NNNN-clean.png`; the marks then clear. Marks are painted onto the saved image, never recorded.
- **Indicator and panels never take focus** from the call app, and the indicator can be dragged out of the way.
- **Voice Trigger** switch (menu, or `screenshots.voice`): with it off the keyword's speech model never loads, so only the camera takes shots. Usually what a call wants.
- **Live transcript for agents** (menu **Live Transcript for Agents**, or `live.enabled`, off by default; a LIVE badge shows while on). Both sides of the call are written as they are said to `live.md` / `live.jsonl`, using the Parakeet model already on the Mac. Works before a recording or partway through.
- **`capture mcp`**, a read-only MCP server so Claude, Codex or any MCP client can follow a call (`live_wait`), look at your screenshots with the marks on (`get_capture`), and read past recordings. See [docs/live.md](docs/live.md).
- `captures.json` entries gain `source`, `annotated` and `clean_file`; recordings from before still read.
- After you pick a region, the app you were in (your call) gets keyboard focus back; the picker used to leave Capture as the active app.
- `scripts/install-app` keeps the version it replaces at `~/Library/Application Support/capture/previous/Capture.app`.
- The indicator and annotation panels stay with their recording through a display going away and coming back, instead of vanishing.
- The screen stream now excludes Capture's whole application, not a snapshot of its windows, so windows opened mid-recording stay out of frames.

- Glass styling across the region picker and recording indicator; removed the persistent dotted frame.
- Indicator stays beneath the region or against the display’s usable bottom edge, including secondary displays and Dock insets.
- Native aperture menu-bar symbol, accessible status descriptions, and readable preparation / failure states.
- Cancel stopped screenshot startups and isolate model cleanup between recordings.
- Cancel pending recording starts, reject denied microphone access, and reselect stale display regions.
- Source export, offline setup guide, and permission-free UI preview.

## 0.1.0

First release of Capture. See [NOTICE.md](NOTICE.md) for upstream attribution.

- Menu-bar app (`Capture.app`) with a **fn + shift** start/stop shortcut.
- Drag-to-select capture region with a dotted border and a recording indicator (timer, live waveform, screenshot count) pinned below it.
- Say the keyword (default "capture") to save a screenshot of the region; no video is kept.
- Each recording is one folder: `transcript.md` with the screenshots inline, `shots/`, `captures.json`, raw audio.
- Mic downmix works with multichannel audio interfaces.
