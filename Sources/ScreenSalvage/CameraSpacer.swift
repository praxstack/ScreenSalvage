import AppKit
import SalvageCore

/// Keeps menu bar icons out from behind the camera when the working area
/// reaches up beside it. An empty menu bar item is stretched across the
/// camera's span: icons on its left end where the camera starts, icons on
/// its right start where the camera ends. `CameraPlacement` decides where it
/// goes; this class puts it there and reads back what macOS made of it.
final class CameraSpacer {
    /// A check run uses its own name, so it leaves the real item's place alone.
    private var name: String { Settings.shared.isTest ? "ScreenSalvageCameraSpacerTest" : "ScreenSalvageCameraSpacer" }
    /// macOS shows an item in its old slot first and moves it to the new one
    /// about 0.9 s later (measured on macOS 27). Reading earlier would judge
    /// the old slot.
    private static let settleTime = 1.1
    private static let rereadTime = 0.2
    private static let watchTime = 1.0

    private var item: NSStatusItem?
    private var timer: Timer?
    private var span: ClosedRange<Double>?
    private var desktopWidth = 0.0
    private var placement: CameraPlacement?
    /// macOS makes an item's window wider than the length asked for.
    private var padding = 16.0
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
        place(preferred: placement.preferred, width: placement.width)
        look(after: Self.settleTime)
    }

    func remove() {
        timer?.invalidate()
        timer = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        span = nil
        desktopWidth = 0
        placement = nil
        reported = ""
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
        if let item { NSStatusBar.system.removeStatusItem(item) }
        // macOS forgets an item's place when the item is taken away, and
        // reads it from the app's standard settings when it is made.
        UserDefaults.standard.set(preferred, forKey: "NSStatusItem Preferred Position \(name)")
        let new = NSStatusBar.system.statusItem(withLength: length(for: width))
        new.autosaveName = name
        new.button?.isEnabled = false
        new.button?.setAccessibilityLabel("Space kept clear for the camera")
        item = new
    }

    private func tick() {
        guard let item, var placement, let window = item.button?.window, let screen = window.screen, window.frame.width > 0 else {
            if self.item != nil { look(after: Self.watchTime) }
            return
        }
        // The laptop panel has its own rules around its camera.
        if let builtin = Displays.builtin(), Displays.screen(for: builtin) == screen {
            look(after: Self.watchTime)
            return
        }
        // A hidden menu bar (a full-screen window, a bar that hides itself)
        // says nothing about where the icons are.
        guard abs(window.frame.maxY - screen.frame.maxY) < 2 else {
            look(after: Self.watchTime)
            return
        }
        let extra = Double(window.frame.width - item.length)
        if (0...40).contains(extra) { padding = extra }

        let rightGap = Double(screen.frame.maxX - window.frame.maxX)
        let action = placement.read(rightGap: rightGap)
        if Settings.shared.isTest { trace("gap \(Int(rightGap)) x \(Int(window.frame.minX - screen.frame.minX)) on \(Int(screen.frame.width)) at \(Int(placement.preferred)) -> \(action)") }
        self.placement = placement
        switch action {
        case .readAgain:
            look(after: Self.rereadTime)
        case .place(let preferred, let width):
            place(preferred: preferred, width: width)
            look(after: Self.settleTime)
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
