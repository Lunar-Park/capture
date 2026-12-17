# Setting up Capture with Codex

Use the README and docs/setup.md. Check macOS 15+, Xcode and Swift 6 availability, disk space and existing installations first. Use a new local checkout. Do not replace a running or installed app, modify global developer settings, accept licenses, or use administrator privileges. Report any missing prerequisite to the user.

When setup is requested, inspect the build and installation scripts. Run ./scripts/build-app with the committed Swift dependency lockfile. Verify with codesign --verify --deep --strict build/Capture.app. For an authorized installation use ./scripts/install-app and verify the installed copy. If an existing copy is found, let its owner finish recording and choose how to update. State the actual path and which checks passed.

Stop before launching. Leave permissions, login items, microphone and screen access to the user. Never inspect their recording folders to validate setup. Adding an MCP connector or enabling a live transcript is a separate opt-in. Explain that connected models can receive screenshots and transcripts, including older sessions. Offer a short user-led practice run on a synthetic screen with no other participants. Tell them about the clean image saved along with annotated copies.
