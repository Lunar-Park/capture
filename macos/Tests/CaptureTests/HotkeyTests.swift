import CoreGraphics
import XCTest

@testable import capture

final class HotkeyTests: XCTestCase {
    func testChordNeedsFnAndShift() {
        XCTAssertTrue(Hotkey.isChord([.maskSecondaryFn, .maskShift]))
        XCTAssertFalse(Hotkey.isChord([.maskSecondaryFn]))
        XCTAssertFalse(Hotkey.isChord([.maskShift]))
    }

    func testOtherModifiersBreakTheChord() {
        XCTAssertFalse(Hotkey.isChord([.maskSecondaryFn, .maskShift, .maskCommand]))
        XCTAssertFalse(Hotkey.isChord([.maskSecondaryFn, .maskShift, .maskAlternate]))
    }
}
