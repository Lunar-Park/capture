# Set up Capture on another Mac

Use a fresh clone of [Capture](https://github.com/Lunar-Park/capture) or a source archive. Never include personal recordings, local settings or signing keys with shared code.

## Build from a source archive

1. Use a Mac running macOS 15 or later. Apple Silicon is recommended for local speech recognition. The current build is native to the Mac that builds it; build on the recipient's Mac if its architecture differs.
2. Install Xcode 16 or later (Swift 6), open it once, and finish its license / component setup. Command Line Tools can build the app, but the XCTest suite needs full Xcode. `swift --version` reports the selected toolchain.
3. Open Terminal in the cloned repository or unpacked source folder. Keep `LICENSE` and `NOTICE.md` with the source.
4. While online, build:

   ```sh
   ./scripts/build-app
   ```

   SwiftPM fetches the dependency versions pinned in `macos/Package.resolved`. No package manager, API key, account, or paid signing account is needed. Builds also support `CAPTURE_SIGN_IDENTITY=- ./scripts/build-app` to explicitly use ad-hoc signing; a Developer ID or local identity can be named instead.
5. Install a new copy:

   ```sh
   ./scripts/install-app
   ```

   Open `~/Applications/Capture.app` yourself. Local builds are ad hoc by default and are not notarized. The installer refuses an existing destination. For updates finish any active recording, quit the app and move your old copy to a safe place first. To roll back, quit and restore that copy.
6. Allow Accessibility for the global **fn + shift** shortcut. Start a short recording from the camera menu, drag a region, and approve Microphone and Screen & System Audio Recording when macOS requests them. These grants must be given on the recipient's Mac. Quit and reopen after changing Screen Recording access if macOS requests it.
7. Wait for the indicator to change from **Preparing…** to a waveform before saying **“capture.”** First use downloads the Whisper speech model and tokenizer; first transcription downloads Parakeet (roughly 600 MB, plus the keyword model). Allow time and several GB of free space. Models load locally on subsequent sessions. The shipped models recognize English.
8. Stop the recording and wait for transcription to finish. Open the recordings folder from the menu and check `transcript.md` and `shots/0001.png`. Headphones avoid speaker echo; `mic_voice_processing` is available for speaker calls, but can duck other playback.

The CLI is inside the app, rather than installed on your shell's `PATH`:

```sh
~/Applications/Capture.app/Contents/MacOS/capture doctor
```

`doctor` reports status without requesting recording access; it creates the configured recordings folder if needed. It cannot verify system-audio permission without starting a real recording.

## Export a source archive

From a clean, committed checkout:

```sh
./scripts/package-source
```

The command writes `build/Capture-source.tar.gz` and `build/Capture-source.tar.gz.sha256`. The archive includes only files committed at `HEAD`, under one `Capture/` directory. It excludes `.git`, build output, untracked local files, and ignored caches. The script refuses uncommitted tracked changes. After copying, verify from the repository root with `shasum -a 256 -c build/Capture-source.tar.gz.sha256` (or compare the printed hash on the recipient's machine).

For a recipient who does not need to develop the app, transfer the built `build/Capture.app` instead, along with this guide. The build script includes `LICENSE`, `NOTICE.md`, and the dependency license notices inside `Capture.app/Contents/Resources/`. Copy the app as a directory with its executable and signature intact. Local/ad-hoc signing is not Apple notarization; if Gatekeeper blocks a trusted copy, use System Settings → Privacy & Security → Open Anyway and follow the prompt. Do not disable Gatekeeper globally. Permissions and login registration do not transfer with the app.

## Fully offline use

Transferring code off network is different from building or starting on a Mac without internet. The source archive contains neither Swift dependencies nor model weights.

One offline option is a built app for the same CPU architecture, plus model caches prepared by completing a short recording **and transcription** while online. Copy the complete model/tokenizer cache trees to the same home-relative locations on the recipient's Mac:

- `~/Library/Application Support/capture/models/` — Whisper model and tokenizer downloads.
- FluidAudio's Parakeet cache under `~/Library/Application Support/FluidAudio/Models/` (the exact model directory is dependency-managed).

Preserve model license files. Core ML may compile weights for the receiving hardware on first load.

**Verify the copied app and models on the recipient's Mac with networking disconnected before relying on offline capture.** A complete source build without internet additionally needs the SwiftPM dependencies and toolchain already available on that Mac; an archive alone cannot provide those. Recordings themselves never need uploading. An optional `on_stop` hook is your command and may have its own network behavior.

## Start at login or remove it

Run these using the installed app's binary:

```sh
~/Applications/Capture.app/Contents/MacOS/capture install --launch-at-login
~/Applications/Capture.app/Contents/MacOS/capture install --uninstall
```

The agent points at the installed executable; register it again after moving the app. To remove Capture, unregister the agent, quit from the menu, and remove `Capture.app`. Recordings in `~/Recordings`, settings in `~/.config/capture`, and model caches remain until you deliberately remove them.

## Developer verification without privacy prompts

```sh
cd macos
swift test
```

If the active developer directory is Command Line Tools and XCTest cannot be found, select full Xcode for that command only:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

From the repository root, `./scripts/preview-ui` renders the actual indicator with synthetic levels, counts, durations, and startup/error states to `build/ui-preview.png`. This does not start Capture, ask for recording permissions, or download speech models. Offscreen rendering checks layout and clipping; native desktop blur, monitor changes, and actual capture still need a manual check.

The real keyword-model test is opt-in and may download model weights and use the installed system speech voice:

```sh
cd macos
CAPTURE_LIVE_TEST=1 swift test --filter LiveWhisperIntegrationTests
```

To verify a local build, manually check: fn + shift starts and stops once; Esc cancels selection; the waveform sits below the region without a dotted frame; a bottom-edge selection keeps the indicator visible; screenshot count increments after the keyword; neither the indicator nor picker appears in screenshots; both audio tracks and the final transcript contain the expected content. Check a second monitor and a Dock inset if those are part of the recipient's setup.
