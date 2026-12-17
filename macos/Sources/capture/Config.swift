import Foundation

/// Optional user config at ~/.config/capture/config.json:
///
///     {
///       "recordings_dir": "~/Recordings",
///       "transcription": { "enabled": true, "engine": "parakeet" },
///       "mic_voice_processing": false,
///       "on_stop": "my-hook"
///     }
///
/// Resolution order for the recordings root: --out flag > config file >
/// ~/Recordings. `on_stop` is a shell command spawned with the session
/// directory as its argument — after the transcript is written, or right
/// after recording when transcription is disabled.
enum Config {
    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/capture/config.json")

    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Recordings", isDirectory: true)

    /// The configured recordings root, or nil if no config file / no key.
    static func recordingsDir() -> URL? {
        guard let dir = load()?["recordings_dir"] as? String, !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Shell command to spawn after each session's transcript is written (or
    /// after recording, if transcription is disabled), or nil.
    static func onStop() -> String? {
        guard let cmd = load()?["on_stop"] as? String, !cmd.isEmpty else { return nil }
        return cmd
    }

    /// Whether finished recordings are transcribed automatically. Default on.
    static func transcriptionEnabled() -> Bool {
        transcription()?["enabled"] as? Bool ?? true
    }

    /// Configured engine name. Only "parakeet" ships today; the coordinator
    /// warns and falls back for anything else.
    static func transcriptionEngine() -> String {
        transcription()?["engine"] as? String ?? "parakeet"
    }

    private static func transcription() -> [String: Any]? {
        load()?["transcription"] as? [String: Any]
    }

    /// Apple voice processing (acoustic echo cancellation) on the mic, so
    /// speaker playback doesn't bleed into the mic track and get transcribed
    /// as "me". Default off — the live voice unit ducks all other playback,
    /// and on headphones there's no echo to cancel anyway. Set true when
    /// recording meetings through the speakers.
    static func micVoiceProcessing() -> Bool {
        load()?["mic_voice_processing"] as? Bool ?? false
    }

    /// Spoken word that triggers a screenshot of the capture region. Default
    /// "capture". Config: `"screenshots": { "keyword": "capture", "cooldown_seconds": 3 }`.
    static func screenshotKeyword() -> String {
        let k = screenshots()?["keyword"] as? String ?? ""
        return k.isEmpty ? "capture" : k
    }

    /// Minimum seconds between two screenshots, so saying the word twice in
    /// one breath takes one.
    static func screenshotCooldownSeconds() -> Double {
        screenshots()?["cooldown_seconds"] as? Double ?? 3
    }

    /// Whether each recording starts with the region picker. Default on.
    static func askRegionEachTime() -> Bool {
        screenshots()?["ask_each_time"] as? Bool ?? true
    }

    /// Whether saying the keyword takes a screenshot. Default on. Off, the
    /// speech model for it never loads and only the camera button works,
    /// which is what a call usually wants. The menu's Voice Trigger item
    /// overrides this (`Preferences`).
    static func screenshotVoice() -> Bool {
        screenshots()?["voice"] as? Bool ?? true
    }

    private static func screenshots() -> [String: Any]? {
        load()?["screenshots"] as? [String: Any]
    }

    /// Whether the live transcript feed for agents starts with each
    /// recording. Default off. The menu's Live Transcript item overrides this
    /// (`Preferences`). Config: `"live": { "enabled": true }`.
    static func liveEnabled() -> Bool {
        live()?["enabled"] as? Bool ?? false
    }

    private static func live() -> [String: Any]? {
        load()?["live"] as? [String: Any]
    }

    /// Parse the config file. A malformed config is reported on stderr rather
    /// than silently ignored — recordings landing in an unexpected place is
    /// worse than a warning.
    private static func load() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        guard
            let data = try? Data(contentsOf: path),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            FileHandle.standardError.write(
                Data(
                    "warning: \(path.path) is not valid JSON — ignoring config\n".utf8
                ))
            return nil
        }
        return json
    }

    /// Resolve the recordings root from an optional CLI override.
    static func resolveRoot(cliOverride: String?) -> URL {
        if let cliOverride {
            return URL(
                fileURLWithPath: (cliOverride as NSString).expandingTildeInPath,
                isDirectory: true
            )
        }
        return recordingsDir() ?? defaultRoot
    }
}
