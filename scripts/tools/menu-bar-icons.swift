// Checks the real menu bar from outside the app, through Accessibility.
//
//   menu-bar-icons LOW HIGH            lists the icons on the main display and
//                                      exits with 1 if one lies in LOW...HIGH pt
//                                      (with --desktop W first: LOW and HIGH
//                                      are on a desktop W pt wide)
//   menu-bar-icons --watch S LOW HIGH  looks many times for S seconds and says
//                                      for how long icons were in there
//   menu-bar-icons --grow PT S         shows an icon at the far right for S
//                                      seconds that grows by PT after 1 s
import Cocoa

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

struct Icon {
    let owner: String
    let label: String
    let low: Double
    let high: Double
}

struct Owner {
    let name: String
    let element: AXUIElement
}

/// Apps that had time to answer and did not. They may own an icon.
var silent: [String] = []

/// Every app with menu bar icons. Asking all processes takes seconds, so it
/// is done once. Most of those without an answer are widgets and helpers,
/// which refuse at once; only an app that lets the time run out is suspect.
func findOwners() -> [Owner] {
    var owners: [Owner] = []
    for app in NSWorkspace.shared.runningApplications {
        if ["appex", "xpc"].contains(app.bundleURL?.pathExtension ?? "") { continue }
        // Suspended web pages time out too, and have no icons.
        if app.bundleIdentifier?.hasPrefix("com.apple.WebKit.") ?? false { continue }
        let owner = Owner(name: app.localizedName ?? "?", element: AXUIElementCreateApplication(app.processIdentifier))
        AXUIElementSetMessagingTimeout(owner.element, 0.5)
        var value: CFTypeRef?
        let started = Date()
        var result = AXUIElementCopyAttributeValue(owner.element, "AXExtrasMenuBar" as CFString, &value)
        if result == .cannotComplete, Date().timeIntervalSince(started) > 0.4 {
            result = AXUIElementCopyAttributeValue(owner.element, "AXExtrasMenuBar" as CFString, &value)
            if result == .cannotComplete { silent.append(owner.name) }
        }
        if result == .success { owners.append(owner) }
    }
    return owners
}

/// How often each app with icons gave no answer, for the report.
var unanswered: [String: Int] = [:]

func displays() -> [CGRect] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &count)
    return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
}

/// Where the icons are on the main display. Accessibility gives their place
/// on the display whose menu bar is active. Icons are packed from the right,
/// so the distance from the right edge carries over. Nil when an app that
/// has icons did not answer this time.
func icons(of owners: [Owner]) -> [Icon]? {
    let screens = displays()
    var found: [Icon] = []
    for owner in owners {
        // No value is an answer: macOS has folded this app's icons away
        // behind its "Show Hidden Menu Bar Items" control.
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(owner.element, "AXExtrasMenuBar" as CFString, &value) == .noValue { continue }
        guard let bar = value,
              let children = attribute(bar as! AXUIElement, "AXChildren") as? [AXUIElement] else {
            unanswered[owner.name, default: 0] += 1
            return nil
        }
        for child in children {
            var origin = CGPoint.zero, size = CGSize.zero
            guard let position = attribute(child, "AXPosition"), let extent = attribute(child, "AXSize") else {
                unanswered[owner.name, default: 0] += 1
                // The app under test makes its empty item anew at each try;
                // the old one stays listed for a while without a place.
                if owner.name == "ScreenSalvage" { continue }
                return nil
            }
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(extent as! AXValue, .cgSize, &size)
            let label = (attribute(child, "AXDescription") as? String) ?? (attribute(child, "AXTitle") as? String) ?? ""
            // The empty item itself is supposed to be there.
            if label == "Space kept clear for the camera" { continue }
            // Icons macOS has no room for are parked off every screen.
            let centre = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
            guard size.width > 0, let screen = screens.first(where: { $0.contains(centre) }), origin.y - screen.minY < 40 else { continue }
            let low = desktopWidth - (screen.maxX - origin.x)
            found.append(Icon(owner: owner.name, label: label, low: low, high: low + size.width))
        }
    }
    return found.isEmpty ? nil : found.sorted { $0.low < $1.low }
}

var arguments = Array(CommandLine.arguments.dropFirst())
/// The desktop the camera's span was measured on; the main display unless told.
var desktopWidth = CGDisplayBounds(CGMainDisplayID()).width
if arguments.first == "--desktop", arguments.count > 2, let width = Double(arguments[1]) {
    desktopWidth = width
    arguments.removeFirst(2)
}

if arguments.first == "--grow", arguments.count == 3, let extra = Double(arguments[1]), let seconds = Double(arguments[2]) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let name = "ScreenSalvageCheckIcon"
    UserDefaults.standard.set(2.0, forKey: "NSStatusItem Preferred Position \(name)")
    let item = NSStatusBar.system.statusItem(withLength: 24)
    item.autosaveName = name
    item.button?.title = "\u{25CF}"
    Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in item.length = 24 + extra }
    Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in exit(0) }
    app.run()
}

guard AXIsProcessTrusted() else { print("no Accessibility permission"); exit(2) }

if arguments.first == "--watch", arguments.count == 4, let seconds = Double(arguments[1]), let low = Double(arguments[2]), let high = Double(arguments[3]) {
    let owners = findOwners()
    // The caller starts the disturbance only once this is looking.
    print("watching"); fflush(stdout)
    let end = Date().addingTimeInterval(seconds)
    var looks = 0, behind = 0, unsure = 0, longest = 0.0
    var since: Date?
    // A clear look from before the disturbance proves nothing, so the last
    // one must be from the end of the watch.
    var lastClear = Date.distantPast
    while Date() < end {
        looks += 1
        let seen = icons(of: owners)
        if seen == nil {
            unsure += 1
        } else if seen!.contains(where: { $0.low < high && $0.high > low }) {
            behind += 1
            if since == nil { since = Date() }
        } else {
            // Counted up to this clear look, so a short stretch is not lost.
            if let since { longest = max(longest, Date().timeIntervalSince(since)) }
            since = nil
            lastClear = Date()
        }
        if let since { longest = max(longest, Date().timeIntervalSince(since)) }
        Thread.sleep(forTimeInterval: 0.05)
    }
    print(String(format: "looked %d times (%d incomplete), icons behind the camera in %d of them, longest stretch %.1f s, at the end: %@", looks, unsure, behind, longest, since == nil ? "clear" : "behind"))
    if !unanswered.isEmpty { print("no answer: \(unanswered)") }
    exit(since != nil ? 1 : end.timeIntervalSince(lastClear) < 2 ? 0 : 2)
}

guard arguments.count == 2, let low = Double(arguments[0]), let high = Double(arguments[1]) else {
    print("usage: menu-bar-icons LOW HIGH"); exit(2)
}
let owners = findOwners()
var look = icons(of: owners)
for _ in 0..<10 where look == nil { Thread.sleep(forTimeInterval: 0.2); look = icons(of: owners) }
guard let all = look else { print("incomplete: an app with icons does not answer"); exit(2) }
let hidden = all.filter { $0.low < high && $0.high > low }
for icon in all {
    print(String(format: "%7.1f to %7.1f  %@ %@%@", icon.low, icon.high, icon.owner, icon.label, hidden.contains { $0.low == icon.low && $0.owner == icon.owner } ? "   <- behind the camera" : ""))
}
let leftEnd = all.filter { $0.high <= low }.map(\.high).max()
let rightStart = all.filter { $0.low >= high }.map(\.low).min()
print("icons: \(all.count), behind the camera: \(hidden.count), last on the left ends at \(leftEnd.map { "\($0)" } ?? "none"), first on the right starts at \(rightStart.map { "\($0)" } ?? "none")")
if !silent.isEmpty { print("did not answer, could own an icon: \(silent.joined(separator: ", "))") }
exit(!hidden.isEmpty ? 1 : silent.isEmpty ? 0 : 2)
