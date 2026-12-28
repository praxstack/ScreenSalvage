import AppKit

// Draws the app icon and writes Support/AppIcon.icns (through iconutil) and
// docs/icon.png. Run: swift scripts/tools/make-icon.swift
// The picture, in pixel art: a screen with a dead strip on the left and
// bottom, stray pixels still lit in it, and the amber crop frame around the
// bright part that still works, with the pointer safe inside.
//
// Edit the maps below to change the picture. One letter is one pixel. The big
// map is 32 wide, so every size from 32 up is an exact multiple and stays
// sharp. 16 has a map of its own, because half of a 32 map is a smudge.

let palette: [Character: UInt32] = [
    "k": 0x191D2C, "d": 0x272D43,                               // dead panel
    "a": 0xFFBD38, "e": 0xC98416,                               // crop handles, crop line
    "c": 0x8BE6FF, "s": 0x3DB9FF, "b": 0x2F7BF6, "i": 0x4A4FE0, // working screen, top to bottom
    "n": 0x2B3570,                                              // a stray pixel going out
    "X": 0x10131C, "W": 0xFFFFFF,                               // pointer
]

let map32 = """
    dkkkdkkkdkkkdkkkdkkkdkkkdkkkdkkk
    kkkdkkkdkkkdkkkdkkkdkkkdkkkdkkkd
    kkdkkkdkkkdkkkdkkkdkkkdkkkdkkkdk
    kdkkkdkkkdkkkdkkkdkkkdkkkdkkkdkk
    dkkkdkkkdkkkdkkkdkkkdkkkdkkkdkkk
    kkkdkkkaaaaaakkdkkkdkaaaaaadkkkd
    kkdkkkdaaaaaaeeeeeeeeaaaaaakkkdk
    kdkkkdkaaccccccccccccccccaakkdkk
    dkkkdskaaccccXcccccccccccaakdkkk
    kkkdkkkaacscsXXcscscscscsaadkkkd
    kkdkkkdaascscXWXcscscscscaakkkdk
    kdkkbdkkessssXWWXssssssssekkkdkk
    dkkkdkkkessssXWWWXsssssssekkdkkk
    kkkdknkdessssXWWWWXssssssekdkkkd
    kkdkkkdkebsbsXWWWWWXsbsbsedkkkdk
    kdkkkdskebbbbXWWWWWWXbbbbekkkdkk
    dkkkdkkkebbbbXWWWXXXXbbbbekkdkkk
    kkkdnkkaabbbbXWXWWXbbbbbbaadkkkd
    kkdkkkdaaibibXXiXWWXbibibaakkkdk
    kdkkkdkaaiiiiiiiiXXXiiiiiaakkdkk
    dkkkdbkaaiiiiiiiiiiiiiiiiaakdkkk
    kkkdkkkaaaaaaeeeeeeeeaaaaaadkkkd
    kkdkkkdaaaaaakdkkkdkkaaaaaakkkdk
    kdkkkdkkkdkkkdkkkdkkkdkkkdkkkdkk
    dkkkdkkkbkkkdkkndkkkskkkdbkkdkkk
    kkkdkkkdkkkdskkdkkkdkkknkkkdkkkd
    kkdkkkdkkkdkkkdkkbdkkkdkkkdkkkdk
    kdkkkdkkkdnkkdkkkdkkknkkkdkkkdkk
    dkkkdkkkdkkkdkkkdkkkdkkkdkkkdkkk
    kkkdkkkdkkkdkkkdkkkdkkkdkkkdkkkd
    kkdkkkdkkkdkkkdkkkdkkkdkkkdkkkdk
    kdkkkdkkkdkkkdkkkdkkkdkkkdkkkdkk
    """.split(separator: "\n").map(Array.init)

let map16 = """
    kkkkkkkkkkkkkkkk
    kkkkkkkkkkkkkkkk
    kkkkaaacccaaakkk
    kkkkacccccccakkk
    kkskaXccccccakkk
    kkkkXWXsssssskkk
    kkbkXWWXssssskkk
    kkkkXWWWXbbbbkkk
    kkkkaWWXbbbbakkk
    kkkkaXXWXbbbakkk
    kkkkaaaXiiaaakkk
    kkkkkkkkkkkkkkkk
    kkkkbkkskkbkkkkk
    kkkkkkkkkkkkkkkk
    kkkkkkkkkkkkkkkk
    kkkkkkkkkkkkkkkk
    """.split(separator: "\n").map(Array.init)

for map in [map32, map16] {
    precondition(map.allSatisfy { $0.count == map.count && $0.allSatisfy { palette[$0] != nil } }, "a map must be square and use only palette letters")
}

func draw(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let map = size < 32 ? map16 : map32
    precondition(size % map.count == 0, "pixels would not line up at \(size)")

    // The usual macOS tile shape: 824 of 1024, corner 186.
    let s = CGFloat(size) / 1024
    g.addPath(CGPath(roundedRect: CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), cornerWidth: 186 * s, cornerHeight: 186 * s, transform: nil))
    g.clip()

    let cell = size / map.count
    for (row, line) in map.enumerated() {
        for (column, letter) in line.enumerated() {
            let hex = palette[letter]!
            g.setFillColor(CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1))
            // Row 0 is the top; the context counts from the bottom.
            g.fill(CGRect(x: column * cell, y: size - (row + 1) * cell, width: cell, height: cell))
        }
    }
    return rep
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent(".build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    let data = draw(size: points * scale).representation(using: .png, properties: [:])!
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
