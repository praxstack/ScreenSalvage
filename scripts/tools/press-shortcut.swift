import CoreGraphics
import Foundation

// Presses Control-Option-Command-Escape, the ScreenSalvage stop shortcut.
// The terminal that runs this needs the Accessibility permission.
guard CGPreflightPostEventAccess() else {
    print("no permission to post key presses")
    exit(2)
}
let source = CGEventSource(stateID: .hidSystemState)
for down in [true, false] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down) else { exit(1) }
    event.flags = [.maskControl, .maskAlternate, .maskCommand]
    event.post(tap: .cghidEventTap)
    usleep(40_000)
}
// Let go of the modifiers as well. Otherwise macOS goes on treating them as
// held down, and the next click or key press counts as a shortcut.
for key in [59, 58, 55] as [CGKeyCode] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { exit(1) }
    event.type = .flagsChanged
    event.flags = []
    event.post(tap: .cghidEventTap)
    usleep(10_000)
}
