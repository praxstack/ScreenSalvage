import AppKit

// Draws the app icon and writes Support/AppIcon.icns (through iconutil) and
// docs/icon.png. Run: swift scripts/tools/make-icon.swift
// The picture: a laptop panel with a dead strip on the left and bottom, and
// an amber crop frame around the part that still works.

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let g = context.cgContext
    let s = size / 1024
    g.scaleBy(x: s, y: s)
    // Work top-down, like the screen it shows.
    g.translateBy(x: 0, y: 1024)
    g.scaleBy(x: 1, y: -1)

    func colour(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // The tile.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    g.saveGState()
    g.addPath(tilePath)
    g.clip()
    g.drawLinearGradient(CGGradient(colorsSpace: space, colors: [colour(0x23252C), colour(0x0D0E11)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    g.restoreGState()
    g.addPath(tilePath)
    g.setStrokeColor(colour(0xFFFFFF, 0.08))
    g.setLineWidth(4)
    g.strokePath()

    // The panel, mostly dead.
    let panel = CGRect(x: 196, y: 262, width: 632, height: 468)
    let panelPath = CGPath(roundedRect: panel, cornerWidth: 34, cornerHeight: 34, transform: nil)
    g.addPath(panelPath)
    g.setFillColor(colour(0x050607))
    g.fillPath()
    g.saveGState()
    g.addPath(panelPath)
    g.clip()
    g.setStrokeColor(colour(0xFFFFFF, 0.055))
    g.setLineWidth(10)
    var x: CGFloat = panel.minX - panel.height
    while x < panel.maxX {
        g.move(to: CGPoint(x: x, y: panel.maxY))
        g.addLine(to: CGPoint(x: x + panel.height, y: panel.minY))
        x += 38
    }
    g.strokePath()
    g.restoreGState()
    g.addPath(panelPath)
    g.setStrokeColor(colour(0xFFFFFF, 0.10))
    g.setLineWidth(4)
    g.strokePath()

    // The part that still works: a small desktop.
    let work = CGRect(x: panel.minX + 132, y: panel.minY + 36, width: panel.width - 168, height: panel.height - 168)
    let workPath = CGPath(roundedRect: work, cornerWidth: 12, cornerHeight: 12, transform: nil)
    g.saveGState()
    g.addPath(workPath)
    g.clip()
    g.drawLinearGradient(CGGradient(colorsSpace: space, colors: [colour(0x4A5670), colour(0x2A3040)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: work.minY), end: CGPoint(x: 0, y: work.maxY), options: [])
    g.setFillColor(colour(0xFFFFFF, 0.16))
    g.fill(CGRect(x: work.minX, y: work.minY, width: work.width, height: 30))
    g.restoreGState()
    let dock = CGRect(x: work.midX - 110, y: work.maxY - 50, width: 220, height: 34)
    g.addPath(CGPath(roundedRect: dock, cornerWidth: 12, cornerHeight: 12, transform: nil))
    g.setFillColor(colour(0xFFFFFF, 0.22))
    g.fillPath()

    // The crop frame and its corner handles.
    let amber = colour(0xFFBD38)
    let frame = work.insetBy(dx: -9, dy: -9)
    g.setStrokeColor(amber)
    g.setLineWidth(10)
    g.stroke(frame)
    g.setLineWidth(30)
    g.setLineCap(.square)
    let arm: CGFloat = 72
    for (cx, cy, dx, dy) in [(frame.minX, frame.minY, 1.0, 1.0), (frame.maxX, frame.minY, -1.0, 1.0), (frame.minX, frame.maxY, 1.0, -1.0), (frame.maxX, frame.maxY, -1.0, -1.0)] {
        g.move(to: CGPoint(x: cx + CGFloat(dx) * arm, y: cy))
        g.addLine(to: CGPoint(x: cx, y: cy))
        g.addLine(to: CGPoint(x: cx, y: cy + CGFloat(dy) * arm))
        g.strokePath()
    }
    NSGraphicsContext.current = nil
    return rep
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent(".build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    let data = draw(size: CGFloat(points * scale)).representation(using: .png, properties: [:])!
    try data.write(to: iconset.appendingPathComponent(name))
}
try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
try draw(size: 512).representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("docs/icon.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Support/AppIcon.icns").path]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "wrote Support/AppIcon.icns and docs/icon.png" : "iconutil failed")
