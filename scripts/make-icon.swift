// Original Capture artwork. Run from the source root with Swift on macOS.
import AppKit
let fm = FileManager.default
let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
try fm.createDirectory(at: temp, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: temp) }
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: 1)
}
func draw(_ n: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let gc = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.clear(CGRect(x: 0,y: 0,width: n,height: n))
    ctx.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100,y: 100,width: 824,height: 824),xRadius: 186,yRadius: 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0,height: -16),blur: 34,color: NSColor.black.withAlphaComponent(0.4).cgColor)
    rgb(23,22,35).setFill()
    tile.fill()
    ctx.restoreGState()
    NSGradient(starting: rgb(22,22,32),ending: rgb(69,68,99))!.draw(in: tile,angle: 76)
    NSColor.white.withAlphaComponent(0.23).setStroke()
    tile.lineWidth = 5
    tile.stroke()
    ctx.translateBy(x: 512,y: 512)
    rgb(250,249,244).setStroke()
    for _ in 0..<4 {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 126,y: 241))
        path.line(to: NSPoint(x: 160,y: 241))
        path.curve(to: NSPoint(x: 241,y: 160),controlPoint1: NSPoint(x: 210,y: 241),controlPoint2: NSPoint(x: 241,y: 210))
        path.line(to: NSPoint(x: 241,y: 126))
        path.lineWidth = n <= 32 ? 68 : 48
        path.lineCapStyle = .round
        path.stroke()
        ctx.rotate(by: .pi/2)
    }
    let record = NSBezierPath(ovalIn: NSRect(x: -131,y: -131,width: 262,height: 262))
    NSGradient(starting: rgb(255,75,76),ending: rgb(255,149,116))!.draw(in: record,angle: 118)
    return bitmap.representation(using: .png,properties: [:])!
}
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let png = draw(size*scale)
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try png.write(to: temp.appendingPathComponent(name))
        if size == 256 && scale == 1 { try png.write(to: URL(fileURLWithPath: "docs/icon.png")) }
    }
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c","icns","-o","docs/AppIcon.icns",temp.path]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
