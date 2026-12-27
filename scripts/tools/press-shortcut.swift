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
