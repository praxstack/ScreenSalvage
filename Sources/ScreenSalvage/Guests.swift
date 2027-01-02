import AppKit
import ApplicationServices
import SalvageCore

/// Finds windows that keep themselves out of screen captures, puts them on the
/// panel where they can be seen, and reports where the picture must make way.
/// Only positions are read, never what a window shows.
final class GuestKeeper {
    private struct Found {
        let id: CGWindowID
        let pid: pid_t
        let level: Int
        let frame: CGRect
        let isGuest: Bool
        let isPrompt: Bool
    }

    private enum Outcome { case moved, refused, notAWindow }

    /// The openings in the picture changed. Global points, origin top left.
    var onHoles: (([CGRect]) -> Void)?
    /// An app would not let its hidden window be moved into view.
    var onRefused: ((String) -> Void)?

    /// The visible parts of the guests on the panel.
    private(set) var holes: [CGRect] = []
    /// Where the guests are, so that ordinary sweeps leave them alone.
    private(set) var frames: [CGRect] = []
    /// Hidden windows that cannot be seen in full: still on the desktop, or
    /// reaching out of the working area.
    private(set) var waiting = 0

    private let panel: CGRect
    private let map: GuestMap
    private let room: () -> CGRect
    private enum Errand { case show, makeWay, goHome, leave }
    private var tries: [CGWindowID: [Errand: Int]] = [:]
    /// Windows that Accessibility knows as such. See `GuestRule.highLevels`.
    private var confirmed: Set<CGWindowID> = []
    /// Where guests were before they made way for a macOS password box.
    private var homes: [CGWindowID: CGRect] = [:]
    /// Guests that would not shrink to make way.
    private var stubborn: Set<CGWindowID> = []
    private var pointer = GuestPointer()
    private var ticks = 0
    private var token = GatherToken()
    private var moving = false

    init(panel: CGRect, map: GuestMap, room: @escaping () -> CGRect) {
        self.panel = panel
        self.map = map
        self.room = room
    }

    /// False once the displays were rearranged, so that the places it works
    /// with are out of date.
    func isFor(panel: CGRect, desktop: CGRect) -> Bool {
        self.panel == panel && map.desktop == desktop
    }

    func stop() {
        token.cancel()
        onHoles = nil
        onRefused = nil
    }

    /// Asked about 30 times a second.
    func pointerTarget(from location: CGPoint) -> CGPoint? {
        let buttonDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        ticks += 1
        // While a guest is shown, its opening follows it: closely during a drag.
        if !frames.isEmpty, buttonDown || ticks % 3 == 0 { look(windows()) }
        return pointer.step(at: location, buttonDown: buttonDown, panel: panel, map: map, holes: holes)
    }

    /// Asked twice a second: looks for new guests and keeps the others in view.
    func scan() {
        let windows = windows()
        let present = Set(windows.map(\.id))
        homes = homes.filter { present.contains($0.key) }
        look(windows)
        let guests = windows.filter(\.isGuest)
        tries = tries.filter { present.contains($0.key) }
        guard WindowGatherer.isTrusted, !moving,
              !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
        let space = room()
        let prompts = promptsOnPanel(windows)
        if prompts.isEmpty { stubborn = [] }
        for guest in guests {
            let onDesktop = isOn(map.desktop, guest.frame), onPanel = isOn(panel, guest.frame)
            guard onDesktop || onPanel else { continue }
            // It made way, perhaps over the edge, and waits there.
            if onPanel, homes[guest.id] != nil, !prompts.isEmpty, !prompts.contains(where: { $0.intersects(guest.frame) }) {
                tries[guest.id] = nil
                continue
            }
            var target = guest.frame
            if onDesktop {
                target = map.placed(guest.frame, in: space)
            } else if !GuestMap.fits(guest.frame, in: space) {
                target = GuestMap.fitted(guest.frame, in: space)
            }
            // Closing the opening hides other guests behind a password box.
            // One that is above the picture has to step aside instead.
            var errand = Errand.show
            if GuestRule.coversPicture(level: guest.level) {
                if prompts.contains(where: { $0.intersects(target) }) {
                    if homes[guest.id] == nil { homes[guest.id] = target }
                    target = stubborn.contains(guest.id)
                        ? GuestMap.beside(guest.frame, prompts, in: space)
                        : GuestMap.aside(target, from: prompts, in: space)
                    errand = .makeWay
                } else if prompts.isEmpty, onPanel, let home = homes[guest.id] {
                    target = GuestMap.fitted(home, in: space)
                    errand = .goHome
                }
            }
            if onPanel, isShown(guest), WindowGatherer.same(target, guest.frame) {
                tries[guest.id] = nil
                if errand == .goHome { homes[guest.id] = nil }
                continue
            }
            // Its place is remembered until it is back there, or will not go.
            if attempt(guest, to: target, errand) { return }
            if errand == .goHome { homes[guest.id] = nil }
        }
        // macOS boxes aside, only windows at the ordinary level are swept back
        // to the desktop. Any other one brought here goes back from here.
        for window in windows where !window.isGuest && window.level != 0 && confirmed.contains(window.id) && isOn(panel, window.frame) {
            let target = GuestMap(desktop: map.area, area: map.desktop).placed(window.frame, in: map.desktop)
            if attempt(window, to: target, .leave) { return }
        }
    }

    /// False when it was tried often enough.
    private func attempt(_ window: Found, to target: CGRect, _ errand: Errand) -> Bool {
        let count = tries[window.id]?[errand] ?? 0
        guard count < GuestRule.tries else { return false }
        tries[window.id, default: [:]][errand] = count + 1
        move(window, to: target, errand, lastTry: count + 1 == GuestRule.tries)
        return true
    }

    /// Whether there may be an opening for this guest.
    private func isShown(_ guest: Found) -> Bool {
        !GuestRule.needsConfirming(level: guest.level) || confirmed.contains(guest.id)
    }

    /// The macOS password boxes, at the place where their picture is.
    private func promptsOnPanel(_ windows: [Found]) -> [CGRect] {
        windows.filter { $0.isPrompt && isOn(map.desktop, $0.frame) }.map { map.toPanel($0.frame) }
    }

    private func isOn(_ display: CGRect, _ frame: CGRect) -> Bool {
        display.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func look(_ windows: [Found]) {
        let guests = windows.filter { $0.isGuest && isOn(panel, $0.frame) && isShown($0) }
        frames = guests.map(\.frame)
        waiting = windows.filter { $0.isGuest && isOn(map.desktop, $0.frame) }.count
            + guests.filter { !GuestMap.fits($0.frame, in: map.area) }.count
        // The menus and sheets of a guest open beside it on the panel.
        let owners = Set(guests.map(\.pid))
        var open = windows
            .filter { owners.contains($0.pid) && isOn(panel, $0.frame) }
            .map { $0.frame.intersection(map.area) }
            .filter { !$0.isNull && $0.width > 1 && $0.height > 1 }
        // A macOS password box is in the picture. A guest must not cover it.
        let prompts = promptsOnPanel(windows)
        if prompts.contains(where: { prompt in open.contains { $0.intersects(prompt) } }) { open = [] }
        guard open != holes else { return }
        holes = open
        onHoles?(open)
    }

    private func windows() -> [Found] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        let own = getpid()
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let level = info[kCGWindowLayer as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dictionary) else { return nil }
            let sharing = info[kCGWindowSharingState as String] as? Int ?? 1
            let big = frame.width > 80 && frame.height > 80
            let owner = level == 0 || !big ? nil : NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return Found(
                id: id, pid: pid, level: level, frame: frame,
                isGuest: big && GuestRule.isGuest(sharing: sharing, level: level, owner: owner)
                    // A window that fills the panel may have been brought there.
                    && !(!confirmed.contains(id) && GuestRule.isVeil(frame, level: level, display: isOn(panel, frame) ? panel : map.desktop)),
                isPrompt: big && StrayRule.isPrompt(level: level, owner: owner)
            )
        }
    }

    private func move(_ guest: Found, to target: CGRect, _ errand: Errand, lastTry: Bool) {
        moving = true
        let token = self.token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Self.place(guest, at: target, token: token)
            DispatchQueue.main.async {
                guard let self, !token.isCancelled else { return }
                self.moving = false
                switch outcome {
                case .moved:
                    if errand == .goHome { self.homes[guest.id] = nil }
                    if errand != .leave, self.confirmed.insert(guest.id).inserted { Log.info("showing a window that hides from screen capture") }
                    self.look(self.windows())
                case .refused:
                    if errand == .makeWay { self.stubborn.insert(guest.id) }
                    guard errand == .show, lastTry else { return }
                    let name = NSRunningApplication(processIdentifier: guest.pid)?.localizedName ?? "An app"
                    Log.info("a window that hides from screen capture could not be moved")
                    self.onRefused?(name)
                case .notAWindow:
                    break // An overlay, not something to work in.
                }
            }
        }
    }

    private static func place(_ guest: Found, at target: CGRect, token: GatherToken) -> Outcome {
        let app = AXUIElementCreateApplication(guest.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return .refused }
        guard let window = windows.first(where: {
            guard let frame = WindowGatherer.frame(of: $0) else { return false }
            return WindowGatherer.same(frame, guest.frame)
        }) else { return .notAWindow }
        if token.isCancelled { return .refused }
        guard WindowGatherer.set(target, of: window) else { return .refused }
        // On one display a window glides to its new place, and a change of size
        // meanwhile stops it on the way. So look where it ended up, and then
        // size and place it again, one after the other.
        for _ in 0..<3 {
            usleep(300_000)
            guard !token.isCancelled, !CGEventSource.buttonState(.combinedSessionState, button: .left),
                  let now = WindowGatherer.frame(of: window), !WindowGatherer.same(now, target) else { break }
            if abs(now.width - target.width) >= 2 || abs(now.height - target.height) >= 2 {
                WindowGatherer.resize(window, to: target.size)
                usleep(300_000)
                if token.isCancelled { break }
            }
            WindowGatherer.place(window, at: target.origin)
        }
        guard let now = WindowGatherer.frame(of: window) else { return .refused }
        // An app may insist on a size. It must still end up inside the target.
        return GuestMap.fits(now, in: target) ? .moved : .refused
    }
}
