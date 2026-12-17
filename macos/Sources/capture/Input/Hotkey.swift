import ApplicationServices
import CoreGraphics
import Foundation

/// The global shortcut that starts and stops a recording: fn + shift held
/// together, with no other modifier. It fires once when the chord is
/// completed and re-arms only after both keys are released, so holding it
/// never repeats.
///
/// A listen-only tap on `flagsChanged` is enough because both keys are
/// modifiers, and it keeps ordinary keystrokes out of this process entirely.
/// Needs the Accessibility permission. macOS silently disables a tap that
/// stalls; the watchdog re-enables it.
@MainActor
final class Hotkey {
    enum HotkeyError: Error, CustomStringConvertible {
        case notTrusted
        case tapCreateFailed

        var description: String {
            switch self {
            case .notTrusted:
                return "Accessibility permission needed for the fn + shift shortcut (System Settings → Privacy & Security → Accessibility and Input Monitoring)"
            case .tapCreateFailed:
                return "couldn't register the fn + shift shortcut"
            }
        }
    }

    /// True when `flags` is exactly the fn + shift chord.
    nonisolated static func isChord(_ flags: CGEventFlags) -> Bool {
        let wanted: CGEventFlags = [.maskSecondaryFn, .maskShift]
        let others: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        return flags.contains(wanted) && flags.isDisjoint(with: others)
    }

    private var onPress: (() -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var watchdog: Timer?
    private var armed = true

    /// Ask for Accessibility if not yet granted (shows the system prompt once).
    static func requestTrust() -> Bool {
        let key = "AXTrustedCheckOptionPrompt"
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start(onPress: @escaping () -> Void) throws {
        guard AXIsProcessTrusted() else { throw HotkeyError.notTrusted }
        // The tap also needs Input Monitoring; ask for it once, quietly if held.
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        self.onPress = onPress

        let mask: CGEventMask = 1 << CGEventType.flagsChanged.rawValue
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: mask, callback: hotkeyTapCallback, userInfo: userInfo)
        else { throw HotkeyError.tapCreateFailed }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source

        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let tap = self?.tap, !CGEvent.tapIsEnabled(tap: tap) else { return }
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    func stop() {
        watchdog?.invalidate()
        watchdog = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        onPress = nil
    }

    fileprivate func handle(_ flags: CGEventFlags) {
        if Self.isChord(flags) {
            guard armed else { return }
            armed = false
            onPress?()
        } else if !flags.contains(.maskSecondaryFn) && !flags.contains(.maskShift) {
            armed = true
        }
    }
}

private let hotkeyTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard type == .flagsChanged, let userInfo else { return Unmanaged.passUnretained(event) }
    let hotkey = Unmanaged<Hotkey>.fromOpaque(userInfo).takeUnretainedValue()
    let flags = event.flags
    // The tap runs on the main run loop, so hopping to the main actor is a
    // formality that satisfies strict concurrency.
    MainActor.assumeIsolated { hotkey.handle(flags) }
    return Unmanaged.passUnretained(event)
}
