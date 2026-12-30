import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let names = [(16, "icon_16x16"), (32, "icon_16x16@2x"), (32, "icon_32x32"),
             (64, "icon_32x32@2x"), (128, "icon_128x128"), (256, "icon_128x128@2x"),
             (256, "icon_256x256"), (512, "icon_256x256@2x"),
             (512, "icon_512x512"), (1024, "icon_512x512@2x")]
for (size, name) in names {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
    let bg = NSBezierPath(roundedRect: NSRect(x: 94, y: 94, width: 836, height: 836), xRadius: 194, yRadius: 194)
    NSGradient(starting: NSColor(srgbRed: 0.26, green: 0.40, blue: 0.97, alpha: 1),
               ending: NSColor(srgbRed: 0.16, green: 0.22, blue: 0.61, alpha: 1))?.draw(in: bg, angle: 290)
    NSColor.white.setFill()
    let bubble = NSBezierPath(roundedRect: NSRect(x: 243, y: 331, width: 538, height: 376), xRadius: 94, yRadius: 94)
    bubble.fill()
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 365, y: 363))
    tail.line(to: NSPoint(x: 359, y: 268))
    tail.curve(to: NSPoint(x: 382, y: 257), controlPoint1: NSPoint(x: 358, y: 254), controlPoint2: NSPoint(x: 371, y: 249))
    tail.line(to: NSPoint(x: 514, y: 363))
    tail.close()
    tail.fill()
    let text = NSAttributedString(string: "CC", attributes: [
        .font: NSFont.systemFont(ofSize: 220, weight: .heavy),
        .foregroundColor: NSColor(srgbRed: 0.19, green: 0.27, blue: 0.72, alpha: 1),
        .kern: -13
    ])
    let extent = text.size()
    text.draw(at: NSPoint(x: 512 - extent.width / 2, y: 519 - extent.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
}
