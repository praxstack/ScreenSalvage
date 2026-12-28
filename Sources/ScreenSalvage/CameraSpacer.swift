import AppKit
import SalvageCore

/// Keeps menu bar icons out from behind the camera when the working area
/// reaches up beside it. An empty menu bar item is stretched across the
/// camera's span: icons on its left end where the camera starts, icons on
/// its right start where the camera ends. `CameraPlacement` decides where it
/// goes; this class puts it there and reads back what macOS made of it.
final class CameraSpacer {
    /// A check run uses its own name, so it leaves the real item's place alone.
    private static var baseName: String { Settings.shared.isTest ? "ScreenSalvageCameraSpacerTest" : "ScreenSalvageCameraSpacer" }
    /// How long a new item takes to reach its place: about 0.1 s, measured on
    /// macOS 27. `landingLimit` is for a busy Mac.
    private static let landingTime = 0.12
    private static let landingLimit = 1.5
    private static let rereadTime = 0.05
    private static let watchTime = 1.0

    private var item: NSStatusItem?
    private var timer: Timer?
    private var moveObserver: NSObjectProtocol?
    private var placedAt = Date.distantPast
    private var span: ClosedRange<Double>?
    private var desktopWidth = 0.0
    private var placement: CameraPlacement?
    /// macOS makes an item's window wider than the length asked for.
    private static let usualPadding = 16.0
    private var padding = CameraSpacer.usualPadding
    /// The look under way was asked for by a push, not by the clock.
    private var hurried = false
    private var reported = ""

    /// A nil span takes the empty item away.
    func update(span: ClosedRange<Double>?, desktopWidth: Double) {
        if span == self.span, desktopWidth == self.desktopWidth { return }
        remove()
        guard let span else { return }
        self.span = span
        self.desktopWidth = desktopWidth
        let settings = Settings.shared
        let placement = CameraPlacement(
            span: span,
            desktopWidth: desktopWidth,
            savedPreferred: settings.cameraSpacerPosition,
            settledSpare: settings.cameraSpacerSpare
        )
        self.placement = placement
        Log.info(String(format: "camera spacer: the camera covers %.0f to %.0f pt of the menu bar", span.lowerBound, span.upperBound))
        // macOS says at once when the icons to the right push the item along.
        // Waiting for the next look would leave them under the camera.
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = self.item?.button?.window, note.object as? NSWindow === window else { return }
            self.moved(window)
        }
        place(preferred: placement.preferred, width: placement.width)
    }

    func remove() {
        timer?.invalidate()
        timer = nil
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        moveObserver = nil
        takeAway()
        span = nil
        desktopWidth = 0
        placement = nil
        reported = ""
        traced = ""
        padding = Self.usualPadding
        hurried = false
    }

    private func look(after delay: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func length(for width: Double) -> CGFloat {
        CGFloat(max(1, width - padding).rounded())
    }

    private func place(preferred: Double, width: Double) {
        takeAway()
        // A new name each time: macOS shows an item whose name it knows in its
        // old slot for up to 0.9 s before it moves it to the new one.
        let name = "\(Self.baseName)-\(UUID().uuidString)"
        // macOS reads an item's place from the app's standard settings when
        // the item is made.
        UserDefaults.standard.set(preferred, forKey: "NSStatusItem Preferred Position \(name)")
        let new = NSStatusBar.system.statusItem(withLength: length(for: width))
        new.autosaveName = name
        new.button?.isEnabled = false
        new.button?.setAccessibilityLabel("Space kept clear for the camera")
        item = new
        placedAt = Date()
        look(after: Self.landingTime)
    }

    /// Removes the item, and what macOS stored under its name or under one
    /// that a killed run left behind.
    private func takeAway() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("NSStatusItem ") && (key.hasSuffix(" \(Self.baseName)") || key.contains(" \(Self.baseName)-")) {
            defaults.removeObject(forKey: key)
        }
    }

    /// The menu bar the item is in, or nil while its place says nothing: it
    /// has not landed yet, the menu bar is hidden, or it is the laptop
    /// panel's, which has its own rules around its camera.
    private func menuBarScreen(of window: NSWindow) -> NSScreen? {
        guard let screen = window.screen, window.frame.width > 0, abs(window.frame.maxY - screen.frame.maxY) < 2,
              // A new item is at the very edge for a moment. The clock is there.
              window.frame.maxX < screen.frame.maxX - 1 else { return nil }
        if let builtin = Displays.builtin(), Displays.screen(for: builtin) == screen { return nil }
        return screen
    }

    private func moved(_ window: NSWindow) {
        // A new item moves about before it lands.
        guard Date().timeIntervalSince(placedAt) >= Self.landingTime,
              let placement, let timer, timer.fireDate.timeIntervalSinceNow > Self.rereadTime,
              let screen = menuBarScreen(of: window),
              placement.isOff(rightGap: Double(screen.frame.maxX - window.frame.maxX)) else { return }
        hurried = true
        look(after: 0)
    }

    private func tick() {
        guard let item, var placement else { return }
        guard let window = item.button?.window, let screen = menuBarScreen(of: window) else {
            let landing = Date().timeIntervalSince(placedAt) < Self.landingLimit
            look(after: landing ? Self.rereadTime : Self.watchTime)
            return
        }
        let extra = Double(window.frame.width - item.length)
        if (0...40).contains(extra), extra != padding {
            padding = extra
            item.length = length(for: placement.width)
        }

        let rightGap = Double(screen.frame.maxX - window.frame.maxX)
        let action = placement.read(rightGap: rightGap, scheduled: !hurried)
        if action != .readAgain { hurried = false }
        if Settings.shared.isTest { trace("gap \(Int(rightGap)) x \(Int(window.frame.minX - screen.frame.minX)) on \(Int(screen.frame.width)) at \(Int(placement.preferred)) -> \(action)") }
        self.placement = placement
        switch action {
        case .readAgain:
            look(after: Self.rereadTime)
        case .place(let preferred, let width):
            place(preferred: preferred, width: width)
        case .resize(let width):
            item.length = length(for: width)
            look(after: Self.watchTime)
        case .none:
            save(placement)
            // Said only once macOS shows the item where it should be.
            let end = desktopWidth - rightGap - Double(window.frame.width)
            if placement.outcome == .tooManyIcons {
                report("camera spacer: too many icons to the right of the camera; some stay behind it")
            } else {
                report(String(format: "camera spacer in place: icons end at %.0f pt and start again at %.0f pt", end, desktopWidth - rightGap))
            }
            look(after: Self.watchTime)
        }
    }

    /// For check runs: what each look saw, when it changes.
    private var traced = ""
    private func trace(_ line: String) {
        guard line != traced else { return }
        traced = line
        Log.info("camera spacer try: \(line)")
    }

    private func save(_ placement: CameraPlacement) {
        let settings = Settings.shared
        if settings.cameraSpacerPosition != placement.preferred { settings.cameraSpacerPosition = placement.preferred }
        if settings.cameraSpacerSpare != placement.settledSpare { settings.cameraSpacerSpare = placement.settledSpare }
    }

    /// Logs a state once, not every second.
    private func report(_ line: String) {
        // Icons to the right change width all the time (clocks, percentages),
        // so only a move of several points is worth a new line.
        func words(_ text: String) -> String { text.replacingOccurrences(of: #"\d"#, with: "", options: .regularExpression) }
        func numbers(_ text: String) -> [Double] { text.split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) } }
        let now = numbers(line), before = numbers(reported)
        let moved = now.count != before.count || zip(now, before).contains { abs($0 - $1) > 40 }
        guard words(line) != words(reported) || moved else { return }
        reported = line
        Log.info(line)
    }
}
