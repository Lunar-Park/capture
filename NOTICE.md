# Attribution

Capture is maintained by Lunar Park and derives from [Quill](https://github.com/humanitas-labs/quill) by Humanitas Labs. The original audio recording, recovery, and transcription foundations are used under the MIT license. The original copyright and license text are retained in [LICENSE](LICENSE); include both files with source and binary handoffs.

The new application icon is original vector artwork defined by `scripts/make-icon.swift` and included under the same MIT license. It uses only drawn shapes. Run `swift scripts/make-icon.swift` on macOS from the repository root to regenerate the PNG and icon set.

Capture uses these Swift packages and their transitive dependencies:

- [Swift Argument Parser](https://github.com/apple/swift-argument-parser) — command-line parsing.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) — local Parakeet transcription.
- [WhisperKit / Argmax](https://github.com/argmaxinc/argmax-oss-swift) — local keyword recognition.

Their licenses are provided in the dependency checkouts when SwiftPM resolves the pinned versions in `macos/Package.resolved`. Preserve those notices when distributing bundled dependencies. Speech model weights have their own upstream licenses; preserve those when transferring model caches.
