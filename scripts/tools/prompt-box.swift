import ApplicationServices
import Cocoa
import LocalAuthentication

// Opens the boxes in which macOS asks for something, while the working area is
// on, and measures how soon each one is back within reach of the pointer.
//
//   prompt-box keychain|touchid|alert
//
// No real password is involved: the keychain is a throwaway one, and every box
// is cancelled. Exit codes: 0 good, 1 not moved, 3 could not be checked.
let kind = CommandLine.arguments.dropFirst().first ?? "keychain"
let owners = [
    "keychain": "com.apple.SecurityAgent",
    "touchid": "com.apple.LocalAuthentication.UIAgent",
    "alert": "com.apple.UserNotificationCenter",
]
guard let owner = owners[kind] else { print("unknown kind"); exit(2) }

func online() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetOnlineDisplayList(16, &ids, &count)
    return Array(ids.prefix(Int(count)))
}
guard let panelID = online().first(where: { CGDisplayIsBuiltin($0) != 0 }),
      let desktopID = online().first(where: { CGDisplayVendorNumber($0) == 0x5353 }) else {
    print("\(kind): the working area is not on"); exit(3)
}
let panel = CGDisplayBounds(panelID), desktop = CGDisplayBounds(desktopID)

func centre(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
func box() -> (level: Int, frame: CGRect, pid: pid_t)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for info in list {
        guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let level = info[kCGWindowLayer as String] as? Int, level != 0,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 80, frame.height > 80,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == owner else { continue }
        return (level, frame, pid)
    }
    return nil
}
func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() { if Date() > end { return false }; pause(0.01) }
    return true
}
let service = "salvage-test-\(UUID().uuidString)"
func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}
func axWindow(_ pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
    guard kind == "keychain" else { return windows.first }
    // SecurityAgent can open another box during the check. Only move or
    // cancel the one that names this run's keychain item.
    return windows.first { window in
        guard let parts = attribute(window, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return parts.contains {
            attribute($0, kAXRoleAttribute) as? String == kAXStaticTextRole
                && (attribute($0, kAXValueAttribute) as? String)?.contains(service) == true
        }
    }
}
@discardableResult func run(_ arguments: [String], waiting: Bool = true) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    if waiting { process.waitUntilExit() }
    return process
}

if box() != nil { print("\(kind): another box is already open; left alone"); exit(3) }

// A window on the panel makes macOS likely to open the box there too.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.screens.first { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == panelID }!
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "salvage-test"
window.setFrameOrigin(NSPoint(x: screen.frame.midX - 250, y: screen.frame.midY - 150))
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
pause(0.3)

let keychain = NSTemporaryDirectory() + service + ".keychain-db"
let context = LAContext()
var alert: CFUserNotification?
var asking: Process?
switch kind {
case "keychain":
    run(["create-keychain", "-p", "salvage-test", keychain])
    run(["add-generic-password", "-a", "test", "-s", service, "-w", "dummy", "-T", "", keychain])
    asking = run(["find-generic-password", "-s", service, "-w", keychain], waiting: false)
case "touchid":
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
        print("touchid: not available (\(error?.localizedDescription ?? "?"))"); exit(3)
    }
    context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "run a ScreenSalvage check (salvage-test)") { _, _ in }
default:
    let text = [kCFUserNotificationAlertHeaderKey: "salvage-test", kCFUserNotificationAlertMessageKey: "A ScreenSalvage check. It closes by itself."] as CFDictionary
    alert = CFUserNotificationCreate(nil, 20, 0, nil, text)
}

func finish(_ code: Int32) -> Never {
    context.invalidate()
    if let alert { CFUserNotificationCancel(alert) }
    if kind == "keychain" {
        // The box outlives the program that asked. Use only the window's
        // own cancel button or cancel action, whatever the language.
        for _ in 0..<3 {
            guard let pid = box()?.pid, let window = axWindow(pid) else { break }
            if let cancel = attribute(window, kAXCancelButtonAttribute),
               let parts = attribute(window, kAXChildrenAttribute) as? [AXUIElement],
               let button = parts.first(where: { CFEqual($0, cancel) }),
               attribute(button, kAXRoleAttribute) as? String == kAXButtonRole {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            } else {
                AXUIElementPerformAction(window, kAXCancelAction as CFString)
            }
            pause(0.8)
        }
        asking?.terminate()
        run(["delete-keychain", keychain])
    }
    pause(0.8)
    if box() != nil {
        print("\(kind): the box is still open after the check")
        exit(1)
    }
    exit(code)
}

guard wait(8, { box() != nil }), let opened = box() else { print("\(kind): no box appeared"); finish(3) }
var since = Date()
var place = panel.contains(centre(opened.frame)) ? "the panel by itself" : desktop.contains(centre(opened.frame)) ? "the working desktop" : "another display"
if !panel.contains(centre(opened.frame)) {
    pause(0.5)
    var origin = CGPoint(x: panel.midX - opened.frame.width / 2, y: panel.midY - opened.frame.height / 2)
    guard let element = axWindow(opened.pid), let value = AXValueCreate(.cgPoint, &origin) else {
        print("\(kind): level \(opened.level), opened on \(place); Accessibility shows no window to put on the panel"); finish(3)
    }
    let result = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    since = Date()
    guard result == .success else { print("\(kind): level \(opened.level), opened on \(place); cannot be put on the panel (\(result.rawValue))"); finish(3) }
    // Only a box that was really seen on the panel says anything.
    guard wait(1, { box().map { panel.contains(centre($0.frame)) } ?? false }) else {
        print("\(kind): level \(opened.level), opened on \(place); was not seen on the panel after the move"); finish(3)
    }
    place += ", then put on the panel"
}
let moved = wait(5) { box().map { desktop.contains(centre($0.frame)) } ?? false }
let took = Date().timeIntervalSince(since)
let old = CGEvent(source: nil)?.location ?? .zero
var reaches = false
if let now = box() {
    CGWarpMouseCursorPosition(centre(now.frame))
    CGAssociateMouseAndMouseCursorPosition(1)
    pause(0.3)
    reaches = CGEvent(source: nil).map { now.frame.contains($0.location) } ?? false
    CGWarpMouseCursorPosition(old)
    CGAssociateMouseAndMouseCursorPosition(1)
}
print(String(format: "%@: level %d, opened on %@; on the working desktop: %@ after %.2f s; pointer reaches it: %@",
             kind, opened.level, place, moved ? "yes" : "no", took, reaches ? "yes" : "no"))
finish(moved && reaches ? 0 : 1)
