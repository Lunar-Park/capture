import Foundation

/// Switches the menu flips while Capture is running. config.json stays
/// hand-edited and is never written by Capture, so a menu choice lives in the
/// app's own defaults and wins over the file; with no choice made yet, the
/// file (and then the built-in default) decides.
// UserDefaults is documented thread-safe; the compiler just can't see it.
struct Preferences: @unchecked Sendable {
    private let defaults: UserDefaults
    private let voiceDefault: @Sendable () -> Bool
    private let liveDefault: @Sendable () -> Bool

    static let voiceKey = "screenshots.voice"
    static let liveKey = "live.enabled"

    static let shared = Preferences()

    init(
        defaults: UserDefaults = .standard,
        voiceDefault: @escaping @Sendable () -> Bool = Config.screenshotVoice,
        liveDefault: @escaping @Sendable () -> Bool = Config.liveEnabled
    ) {
        self.defaults = defaults
        self.voiceDefault = voiceDefault
        self.liveDefault = liveDefault
    }

    /// Whether saying the keyword takes a screenshot.
    var voiceTrigger: Bool {
        get { defaults.object(forKey: Self.voiceKey) as? Bool ?? voiceDefault() }
        nonmutating set { defaults.set(newValue, forKey: Self.voiceKey) }
    }

    /// Whether the live transcript feed for agents runs.
    var liveTranscript: Bool {
        get { defaults.object(forKey: Self.liveKey) as? Bool ?? liveDefault() }
        nonmutating set { defaults.set(newValue, forKey: Self.liveKey) }
    }
}
