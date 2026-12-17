import CoreGraphics
import Foundation

/// A user-selected screen region. `rect` is in the display's own coordinate
/// space, in points, origin top-left (the space ScreenCaptureKit's
/// `sourceRect` uses).
struct CaptureRegion: Sendable, Equatable, Codable {
    let displayID: UInt32
    let rect: CGRect
}
