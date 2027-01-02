import Cocoa
import ScreenCaptureKit

// Opens a window that hides from screen capture, as a browser does while a
// password is typed, and checks that it can be seen and used on the panel
// while the working area is on. Nothing private is involved: the window is
// this tool's own, and the text typed into it is "salvage".
//
// The hidden window cannot be photographed, and that is checked too. A small
// green window of this tool, which can be, sits on it like one of its menus.
//
// Exit codes: 0 good, 1 a check failed, 3 could not be checked.
func online() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetOnlineDisplayList(16, &ids, &count)
    return Array(ids.prefix(Int(count)))
}
guard let panelID = online().first(where: { CGDisplayIsBuiltin($0) != 0 }),
      let desktopID = online().first(where: { CGDisplayVendorNumber($0) == 0x5353 }) else {
    print("the working area is not on"); exit(3)
}
guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { print("needs Accessibility and Screen Recording"); exit(3) }
let panel = CGDisplayBounds(panelID), desktop = CGDisplayBounds(desktopID)
let mainHeight = CGDisplayBounds(CGMainDisplayID()).height

var failures = 0
func check(_ name: String, _ good: Bool, _ detail: String = "") {
    if !good { failures += 1 }
    print("\(good ? "ok" : "NOT OK"): \(name)\(detail.isEmpty ? "" : " (\(detail))")")
}
func pause(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
    }
}
func wait(_ seconds: Double, _ done: () -> Bool) -> Double? {
    let start = Date()
    while !done() { if Date().timeIntervalSince(start) > seconds { return nil }; pause(0.02) }
    return Date().timeIntervalSince(start)
}
/// Global points from the top left, as CoreGraphics counts.
func flipped(_ r: NSRect) -> CGRect { CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height) }
func centre(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
func pointer() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
func jump(_ p: CGPoint) { CGWarpMouseCursorPosition(p); CGAssociateMouseAndMouseCursorPosition(1) }

/// The share of green at a point of a display's picture.
func isGreen(_ id: CGDirectDisplayID, at p: CGPoint) -> Bool? {
    var image: CGImage?
    var finished = false
    Task {
        defer { finished = true }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let display = content.displays.first(where: { $0.displayID == id }) else { return }
        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false
        image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration)
    }
    _ = wait(6) { finished }
    guard let image else { return nil }
    let b = CGDisplayBounds(id)
    guard let c = NSBitmapImageRep(cgImage: image).colorAt(
        x: Int((p.x - b.minX) / b.width * CGFloat(image.width)),
        y: Int((p.y - b.minY) / b.height * CGFloat(image.height))
    )?.usingColorSpace(.sRGB) else { return nil }
    return c.greenComponent > 0.6 && c.redComponent < 0.6 && c.blueComponent < 0.6
}

final class Pad: NSView {
    var clicks = 0
    override func mouseDown(with event: NSEvent) { clicks += 1 }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.finishLaunching()
let size = NSSize(width: 700, height: 500)
/// A second argument is a window level: some apps keep a window above everything.
let level = CommandLine.arguments.dropFirst(2).first.flatMap { Int($0) } ?? 0
let window = NSWindow(
    contentRect: NSRect(x: desktop.midX - 350, y: mainHeight - desktop.midY - 250, width: size.width, height: size.height),
    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
)
window.title = "Hidden from capture"
window.sharingType = .none
window.level = NSWindow.Level(rawValue: level)
window.isReleasedWhenClosed = false
let pad = Pad(frame: NSRect(origin: .zero, size: size))
let field = NSTextField(frame: NSRect(x: 40, y: 60, width: 300, height: 26))
pad.addSubview(field)
window.contentView = pad
let before = pointer()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
window.makeFirstResponder(field)
defer { jump(before) }

func here() -> CGRect { flipped(window.frame) }
let took = wait(5) { panel.contains(centre(here())) }
check("moved to the panel", took != nil, took.map { String(format: "after %.1f s, %.0fx%.0f", $0, here().width, here().height) } ?? "\(here())")
guard took != nil else { window.orderOut(nil); exit(1) }
pause(0.8)

// A green patch stands in for a menu of the window.
let patch = NSWindow(contentRect: NSRect(x: window.frame.midX - 50, y: window.frame.midY - 50, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
patch.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
patch.level = level < 1000 ? .popUpMenu : NSWindow.Level(rawValue: level + 1)
patch.ignoresMouseEvents = true
patch.isReleasedWhenClosed = false
patch.orderFrontRegardless()
pause(0.6)
let spot = centre(flipped(patch.frame))
check("the real window shows through the picture", isGreen(panelID, at: spot) == true)
patch.orderOut(nil)
pause(0.3)

// The pointer: from the desktop onto the window, a click, and off again.
let area = CommandLine.arguments.dropFirst().first.map { $0.split(separator: ",").compactMap { Double($0) } } ?? []
guard area.count == 4 else { print("usage: hidden-window left,right,top,bottom (panel pixels)"); exit(3) }
let pixel = panel.width / CGFloat(CGDisplayCopyDisplayMode(panelID)?.pixelWidth ?? Int(panel.width) * 2)
let shown = CGRect(
    x: panel.minX + area[0] * pixel, y: panel.minY + area[2] * pixel,
    width: panel.width - (area[0] + area[1]) * pixel, height: panel.height - (area[2] + area[3]) * pixel
)
check("clear of the damaged strips", shown.insetBy(dx: -2, dy: -2).contains(here()))
func onDesktop(_ p: CGPoint) -> CGPoint {
    CGPoint(x: desktop.minX + (p.x - shown.minX) * desktop.width / shown.width, y: desktop.minY + (p.y - shown.minY) * desktop.height / shown.height)
}
let aim = centre(here())
jump(onDesktop(aim))
pause(0.3)
let landed = pointer()
check("the pointer moves onto it", hypot(landed.x - aim.x, landed.y - aim.y) < 8, "off by \(Int(hypot(landed.x - aim.x, landed.y - aim.y))) pt")
if here().contains(landed) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: landed, mouseButton: .left)?.post(tap: .cghidEventTap)
        pause(0.1)
    }
}
check("a click reaches it", pad.clicks == 1, "\(pad.clicks)")
window.makeFirstResponder(field)
if NSApp.isActive, window.isKeyWindow {
    for unit in Array("salvage".utf16) {
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            key?.keyboardSetUnicodeString(stringLength: 1, unicodeString: [unit])
            key?.postToPid(getpid())
        }
        pause(0.03)
    }
    pause(0.3)
}
check("typing reaches it", (field.currentEditor()?.string ?? field.stringValue) == "salvage")
let beside = CGPoint(x: here().minX - 15, y: here().midY)
jump(beside)
pause(0.3)
let wanted = onDesktop(beside), now = pointer()
check("the pointer leaves it again", hypot(now.x - wanted.x, now.y - wanted.y) < 8 || desktop.contains(now), "\(Int(now.x)),\(Int(now.y))")

// Dragged by its title bar towards a damaged corner, it stops short of it.
let started = here()
var hand = CGPoint(x: started.midX + 60, y: started.minY + 12)
func mouse(_ type: CGEventType) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: hand, mouseButton: .left)?.post(tap: .cghidEventTap)
}
jump(onDesktop(hand))
pause(0.3)
mouse(.leftMouseDown)
for _ in 0..<30 {
    hand.x -= 18
    hand.y += 8
    mouse(.leftMouseDragged)
    pause(0.02)
}
mouse(.leftMouseUp)
pause(2)
check("it can be dragged", here().midX < started.midX - 50, "moved \(Int(here().midX - started.midX)),\(Int(here().midY - started.midY)) pt")
check("and stays clear of the damaged strips", shown.insetBy(dx: -2, dy: -2).contains(here()))
window.setFrameOrigin(NSPoint(x: started.minX, y: mainHeight - started.maxY))
pause(0.5)

// A macOS box in the picture must not end up behind the window.
var alert: CFUserNotification?
var flags: Int32 = 0
let home = here()
if level < 1000 { patch.orderFrontRegardless() }
pause(0.5)
for stubborn in level < 1000 ? [false] : [false, true] {
if stubborn { print("   the same with a window that will not shrink:"); window.minSize = window.frame.size }
alert = CFUserNotificationCreate(nil, 20, kCFUserNotificationNoteAlertLevel, &flags, [
    kCFUserNotificationAlertHeaderKey: "ScreenSalvage check", kCFUserNotificationAlertMessageKey: "This closes by itself.",
] as CFDictionary)
pause(2)
if level < 1000 {
    check("a macOS box comes before it", isGreen(panelID, at: spot) == false)
} else {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    let box = list.first { ($0[kCGWindowOwnerName as String] as? String) == "UserNotificationCenter" && ($0[kCGWindowLayer as String] as? Int ?? 0) != 0 }
        .flatMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
    if let box, desktop.contains(centre(box)) {
        let scale = shown.width / desktop.width
        let picture = CGRect(x: shown.minX + (box.minX - desktop.minX) * scale, y: shown.minY + (box.minY - desktop.minY) * scale, width: box.width * scale, height: box.height * scale)
        check("it was in the way of a macOS box", home.intersects(picture))
        // One that will not shrink may hang over the edge, but not cover the box.
        check("and steps aside for it", !here().intersects(picture) && (stubborn || shown.insetBy(dx: -2, dy: -2).contains(here())), "\(here())")
    } else {
        check("a macOS box was found on the desktop", false, box.map { "\($0)" } ?? "none")
    }
}
if let alert { CFUserNotificationCancel(alert) }
pause(1.2)
if level < 1000 {
    check("and it is back afterwards", isGreen(panelID, at: spot) == true)
} else {
    check("and it is back afterwards", wait(3) { hypot(here().midX - home.midX, here().midY - home.midY) < 4 } != nil, "\(here())")
}
pause(1.5)
}
window.minSize = NSSize(width: 100, height: 100)
patch.orderOut(nil)

// One that is larger than the panel's working area fills it, and stays.
window.setFrame(NSRect(x: desktop.minX + 170, y: mainHeight - desktop.maxY + 60, width: 1500, height: 950), display: true)
let filled = wait(8) { here().width > 1200 && panel.contains(centre(here())) && shown.insetBy(dx: -2, dy: -2).contains(here()) }
pause(3)
patch.setFrameOrigin(NSPoint(x: window.frame.midX - 50, y: window.frame.midY - 50))
patch.orderFrontRegardless()
pause(0.6)
check("a large one fits in and stays", filled != nil && here().width > 1200 && shown.insetBy(dx: -2, dy: -2).contains(here()) && isGreen(panelID, at: centre(flipped(patch.frame))) == true, "\(here())")
patch.orderOut(nil)

// No longer hidden: an ordinary window again, so it goes back.
window.sharingType = .readOnly
let back = wait(6) { desktop.contains(centre(here())) }
check("back on the desktop once it stops hiding", back != nil, back.map { String(format: "after %.1f s", $0) } ?? "")
window.orderOut(nil)
pause(0.3)
jump(before)
exit(failures == 0 ? 0 : 1)
