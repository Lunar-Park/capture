import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Streams a screen region at a low frame rate and keeps only the last few
/// seconds in memory. Nothing is written to disk: a keyword hit asks for the
/// frame nearest the moment the word was spoken, and only that frame is
/// saved. Frame times are on the recording session's clock, the same one the
/// audio tracks use, so a word timestamp maps straight to a frame.
///
/// Memory is bounded by `frames × region pixels × 4`; a full 5K display at
/// 2 fps over 5 s is roughly 300 MB, a typical window far less.
final class RegionFrameBuffer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    enum BufferError: Error, CustomStringConvertible {
        case screenRecordingDenied
        case displayNotFound(UInt32)

        var description: String {
            switch self {
            case .screenRecordingDenied:
                return "screen recording permission not granted (System Settings → Privacy & Security → Screen Recording)"
            case .displayNotFound(let id): return "display \(id) not found"
            }
        }
    }

    private let clock: SessionClock
    private let fps: Double
    private let lock = NSLock()
    private var ring: FrameRing<CGImage>
    private var received = 0
    private var stream: SCStream?
    private let output = DispatchQueue(label: "com.lunarpark.capture.frames")

    /// Fired once if the stream dies on its own (display unplugged, etc.).
    var onStopped: (@Sendable (Error) -> Void)?

    init(clock: SessionClock, fps: Double = 2, windowSeconds: Double = 5) {
        self.clock = clock
        self.fps = fps
        self.ring = FrameRing(windowMs: Int(windowSeconds * 1000))
    }

    /// True if Screen Recording is already granted; does not prompt.
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    func start(region: CaptureRegion) async throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw BufferError.screenRecordingDenied
        }
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == region.displayID })
        else { throw BufferError.displayNotFound(region.displayID) }

        // Capture's own windows (recording indicator, annotation layer, picker)
        // never appear in frames. Excluding the whole application covers
        // windows opened after the stream starts, like the annotation layer;
        // the window list is the fallback if the app isn't listed.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let own = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let filter =
            ownApps.isEmpty
            ? SCContentFilter(display: display, excludingWindows: own)
            : SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = region.rect
        config.width = Int(region.rect.width * scale)
        config.height = Int(region.rect.height * scale)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(seconds: 1 / fps, preferredTimescale: 600)
        config.queueDepth = 3
        config.showsCursor = true
        config.colorSpaceName = CGColorSpace.sRGB

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: output)
        try await stream.startCapture()
        self.stream = stream
        if Task.isCancelled {
            await stop()
            throw CancellationError()
        }
    }

    func stop() async {
        let current = stream
        stream = nil
        let count = lock.withLock { received }
        FileHandle.standardError.write(Data("capture: screen stream delivered \(count) frames\n".utf8))
        try? await current?.stopCapture()
        lock.withLock { ring.removeAll() }
    }

    /// The buffered frame closest to `ms` on the session clock, or nil if the
    /// stream hasn't delivered one yet.
    func frame(nearestMs ms: Int) -> CGImage? {
        lock.withLock { ring.nearest(toMs: ms) }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let raw = attachments.first?[.status] as? Int,
            SCFrameStatus(rawValue: raw) == .complete,
            let pixels = CMSampleBufferGetImageBuffer(sample)
        else { return }

        guard let image = Self.copy(pixels) else { return }

        let host = CMClockConvertHostTimeToSystemUnits(sample.presentationTimeStamp)
        let ms = clock.millis(atHostTime: host)
        lock.withLock {
            ring.append(image, atMs: ms)
            received += 1
        }
    }

    /// A deep copy of the frame's pixels. The stream recycles a small pool
    /// of surfaces; an image that merely wraps one keeps it checked out, and
    /// after a few of those the stream stops delivering frames.
    private static func copy(_ pixels: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        guard let provider = CGDataProvider(data: Data(bytes: base, count: stride * height) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: stride, space: space,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStopped?(error)
    }
}
