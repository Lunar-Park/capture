# Live transcript and agents

Turn on **Live Transcript for Agents** and Capture writes what is said as it is said, both sides, into the recording's folder. A small connector, `capture mcp`, lets Claude, Codex or any MCP client read it, follow a call line by line, and look at the screenshots you take (marks and all).

It runs on the Mac. Nothing leaves it until an agent you attached reads something, and then that text goes to that agent's provider.

## Before a work call

- The transcript is both sides of the conversation, and a screenshot can be anything on your screen. With an agent attached, what it reads is sent to its provider.
- It is off by default. Turn it on in the menu per call; the indicator shows **LIVE** while it is on, and switching it off mid-call stops the feed at once.
- Capture already records both sides of a call. Whether you may record, and share with an AI service, is a question for your company and the people on the call; this does not change it.

## Turn it on

Menu bar → **Live Transcript for Agents**. It works before a recording or during one. To have it on by default, put this in `~/.config/capture/config.json` (a menu choice, once made, wins over the file):

```json
{ "live": { "enabled": true } }
```

The indicator shows `LIVE…` while the speech model loads (a second or two), then `LIVE`. It is the same Parakeet model the finished transcript uses, and it is never downloaded during a call: if the model isn't on the Mac yet, the indicator shows `LIVE ✕`, a notification says why, the feed stops, and the recording carries on.

You can switch it off and on again in the same call. The log and its numbering carry on from where they were, and `live.md` keeps the earlier part of the call. When you stop recording, the last couple of seconds of speech get one more pass before the feed closes.

## What it writes

In the recording's folder, while the call runs:

| File | What it is |
|---|---|
| `live.md` | The call so far, readable, in clock order, screenshots inline. Rewritten as lines arrive; the last lines say what is being said now |
| `live.jsonl` | The same as an append-only log, one JSON object per line (below) |
| `live.partial.json` | What each speaker is saying right now. Changes every couple of seconds |
| `../live.json` | In the recordings root, only while live: points at the folder being written, with the call's clock. Refreshed every 5 s so a crash is noticed |

A line of `live.jsonl`:

```json
{"seq":12,"type":"segment","speaker":"them","start_ms":75000,"end_ms":77200,"text":"Can you share the deck?"}
{"seq":13,"type":"capture","ms":81400,"index":2,"file":"shots/0002.png","clean_file":"shots/0002-clean.png","annotated":true,"source":"click"}
```

`seq` counts up in the order lines were written (and keeps counting if the feed is switched off and on in one call). Remember the last one you saw and ask for what is after it: the two speakers finish their sentences out of clock order, so a clock time is not a safe place to resume from. Lines never change once written. Times are milliseconds on the recording's clock, the same one `transcript.json` and `captures.json` use.

Anything that reads files can follow a call with no connector at all: `tail -f` the log, or read `live.md`.

## Connect an agent

`capture mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server on stdin and stdout. It only reads the recordings folder: no microphone, no screen, no permissions, and it cannot start or stop anything. The agent launches it; you don't run it yourself.

**Claude Code**

```sh
claude mcp add --scope user capture -- ~/Applications/Capture.app/Contents/MacOS/capture mcp
```

`--scope user` makes it available in every project; without it, the connector is added to the current project only. Claude Code shows the screenshots to the model as images.

Use the full path printed by `echo "$HOME/Applications/Capture.app/Contents/MacOS/capture"` in place of ABSOLUTE_PATH below.

**Claude Desktop**: add to `claude_desktop_config.json`, then restart it:

```json
{
  "mcpServers": {
    "capture": {
      "command": "ABSOLUTE_PATH",
      "args": ["mcp"]
    }
  }
}
```

**Codex**: add to `~/.codex/config.toml`:

```toml
[mcp_servers.capture]
command = "ABSOLUTE_PATH"
args = ["mcp"]
```

Check the permissions in your client. Read access can expose audio transcripts and images to a provider. Use the narrowest scope available. Disabling live transcription does not revoke a configured connector's access to saved files.

Use the matching path if Capture lives elsewhere (`~/Applications/Capture.app/...`). If you record to another folder, add `"--out", "/path"` to the arguments.

## What an agent can ask

| Tool | Use |
|---|---|
| `live_status` | Is a call live? Which one, how long, how many lines and screenshots, and the cursor to continue from |
| `live_transcript` | The finished lines so far. `last_seconds` for catching up, `cursor` for only what is new. Ends with what is being said now and a new cursor |
| `live_wait` | Wait for something new, then return it. A cursor from an earlier recording is noticed and starts over, rather than waiting for the numbers to catch up. Loop it with the last cursor to follow along. Returns on the first new line or screenshot, or after `timeout_seconds` (25 by default) |
| `list_captures` / `get_capture` | The screenshots, and the image itself with what was said around it. Marks you drew are on it, and `clean=true` gives the same frame without them. Large images are scaled to 1600 px |
| `list_sessions` / `read_transcript` | Past recordings and their finished transcripts, paged |

An agent only sees a call when it calls a tool (MCP is pull-based), so it follows along only if told to. Something like:

> Follow my call with Capture. Run `live_status`, then keep calling `live_wait` with the latest cursor. Keep a running summary, list action items and open questions as they come up, and tell me when I'm asked something. If I take a screenshot, look at it with `get_capture`.

Or ask when you need it: "what did they just ask?" (`live_transcript` with `last_seconds: 60`), "look at the screenshot I just took".

Claude Code can also be pushed events without polling, through its channels feature (a research preview that needs a plugin wrapper and `--channels`). That is not built here; the loop above works today in every client.

## How it works, and how good it is

Each track keeps its last 14 seconds. Every 2 seconds while someone is talking, the speech model reads that window (one pass takes about a quarter of a second on an M3 Pro; a track that is quiet for 5 seconds costs nothing). Windows overlap, so the same words arrive again with slightly different times. Words are committed once they are 3 seconds behind the newest audio, or as soon as there is 1.2 seconds of quiet after them; the rest is shown as "being said now". Committed words are grouped into lines at sentence ends and pauses.

So a line lands about 3 to 5 seconds after the sentence ends (measured on an M3 Pro with continuous speech: 3.2 to 5.3 s, median 4.0 s; a longer pause after a sentence makes it land sooner), and lines are a **draft**: the full-quality transcript is still made from the audio when you stop, and it is the one to trust for quotes. If you listen on speakers without headphones, your microphone also hears them, and `me` repeats `them` (set `mic_voice_processing` to cancel the echo).

## Troubleshooting

| Symptom | Fix |
|---|---|
| `Live: no` while recording | The menu's Live Transcript for Agents is off, or the indicator shows `LIVE ✕`. Turn it on; for `✕`, check the notification and model availability |
| `LIVE ✕` on a new Mac | The Parakeet model isn't downloaded yet, and live never downloads it mid-call. Make one normal recording and let its transcript finish, then try again |
| The agent sees nothing | Run `~/Applications/Capture.app/Contents/MacOS/capture mcp` by hand and paste `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`; you should get seven tools back |
| Lines are slow or sparse | A quiet track is skipped on purpose. Very quiet microphones may sit under the speech threshold; raise the input level |
