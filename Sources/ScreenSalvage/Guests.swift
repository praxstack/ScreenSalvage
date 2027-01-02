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
    /// Where the guests are.
    private(set) var frames: [CGRect] = []
    /// The same by app, so that ordinary sweeps leave them alone.
    private(set) var framesByApp: [pid_t: [CGRect]] = [:]
    /// Hidden windows that cannot be seen in full: still on the desktop, or
    /// reaching out of the working area.
    private(set) var waiting = 0

    private let panel: CGRect
    private let map: GuestMap
    private let room: () -> CGRect
    private var tries: [CGWindowID: Int] = [:]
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
        if !frames.isEmpty, buttonDown || ticks % 3 == 0 { look(Self.windows()) }
        return pointer.step(at: location, buttonDown: buttonDown, panel: panel, map: map, holes: holes)
    }

    /// The person asked for their windows: ask the apps that refused once more.
    func retry() {
        tries.removeAll()
        scan()
    }

    /// Asked twice a second: looks for new guests and keeps the others in view.
    func scan() {
        let windows = Self.windows()
        look(windows)
        let guests = windows.filter(\.isGuest)
        tries = tries.filter { entry in guests.contains { $0.id == entry.key } }
        guard WindowGatherer.isTrusted, !moving,
              !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
        let space = room()
        for guest in guests {
            let onDesktop = isOn(map.desktop, guest.frame)
            let target: CGRect
            if onDesktop {
                target = map.placed(guest.frame, in: space)
            } else if isOn(panel, guest.frame), !GuestMap.fits(guest.frame, in: space) {
                target = GuestMap.fitted(guest.frame, in: space)
            } else {
                if isOn(panel, guest.frame) { tries[guest.id] = nil }
                continue
            }
            let count = tries[guest.id, default: 0]
            guard count < GuestRule.tries else { continue }
            tries[guest.id] = count + 1
            move(guest, to: target, lastTry: count + 1 == GuestRule.tries)
            return
        }
    }

    private func isOn(_ display: CGRect, _ frame: CGRect) -> Bool {
        display.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func look(_ windows: [Found]) {
        let guests = windows.filter { $0.isGuest && isOn(panel, $0.frame) }
        frames = guests.map(\.frame)
        waiting = windows.filter { $0.isGuest && isOn(map.desktop, $0.frame) }.count
            + guests.filter { !GuestMap.fits($0.frame, in: map.area) }.count
        // The menus and sheets of a guest open beside it on the panel.
        framesByApp = Dictionary(grouping: guests, by: \.pid).mapValues { $0.map(\.frame) }
        let owners = Set(framesByApp.keys)
        var open = windows
            .filter { owners.contains($0.pid) && isOn(panel, $0.frame) }
            .map { $0.frame.intersection(map.area) }
            .filter { !$0.isNull && $0.width > 1 && $0.height > 1 }
        // A macOS password box is in the picture. A guest must not cover it.
        let prompts = windows.filter { $0.isPrompt && isOn(map.desktop, $0.frame) }.map { map.toPanel($0.frame) }
        if prompts.contains(where: { prompt in open.contains { $0.intersects(prompt) } }) { open = [] }
        guard open != holes else { return }
        holes = open
        onHoles?(open)
    }

    private static func windows() -> [Found] {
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
                isGuest: big && GuestRule.isGuest(sharing: sharing, level: level, owner: owner),
                isPrompt: big && StrayRule.isPrompt(level: level, owner: owner)
            )
        }
    }

    private func move(_ guest: Found, to target: CGRect, lastTry: Bool) {
        moving = true
        let token = self.token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Self.place(guest, at: target, token: token)
            DispatchQueue.main.async {
                guard let self, !token.isCancelled else { return }
                self.moving = false
                switch outcome {
                case .moved:
                    Log.info("showing a window that hides from screen capture")
                    self.look(Self.windows())
                case .refused:
                    guard lastTry else { return }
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
        guard let now = WindowGatherer.frame(of: window) else { return .refused }
        // An app may insist on a size. It must still end up inside the target.
        return GuestMap.fits(now, in: target) ? .moved : .refused
    }
}
