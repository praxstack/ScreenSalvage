import AppKit
import SalvageCore

/// Keeps menu bar icons out from behind the camera when the working area
/// reaches up beside it. An empty menu bar item is stretched across the
/// camera's span: icons on its left end where the camera starts, icons on
/// its right start where the camera ends.
final class CameraSpacer {
    private static let name = "ScreenSalvageCameraSpacer"
    private static var positionKey: String { "NSStatusItem Preferred Position \(name)" }
    /// The unused room to the right of the camera when the last search for
    /// the best place ended. The same room again means the same icons, so
    /// the search is not repeated at every switch-on.
    private static let settledKey = "cameraSpacerSpare"
    /// The place that worked last time. macOS forgets an item's place when
    /// the item is taken away, so it is kept here as well.
    private static let savedKey = "cameraSpacerPosition"
    private static let startLength: CGFloat = 24
    private static let worthAnIcon = 36.0
    private static let searchLimit = 7

    private var item: NSStatusItem?
    private var timer: Timer?
    private var span: ClosedRange<Double>?
    private var desktopWidth = 0.0
    private var preferred = 0.0
    private var padding: Double?
    private var placedAt = Date.distantPast
    private var moves = 0
    private var reported = ""

    // The search for the place furthest left that still keeps every icon on
    // its right clear of the camera. `low` is known to be good, `high` bad.
    private var searching = false
    private var searched = false
    private var low = 0.0
    private var high: Double?
    private var lowGap = 0.0
    private var probes = 0

    /// A nil span takes the empty item away.
    func update(span: ClosedRange<Double>?, desktopWidth: Double) {
        if span == self.span, desktopWidth == self.desktopWidth { return }
        remove()
        guard let span else { return }
        self.span = span
        self.desktopWidth = desktopWidth
        let room = desktopWidth - span.upperBound
        // The first time, start a little inside the room to the right of
        // the camera.
        let stored = UserDefaults.standard.double(forKey: Self.savedKey)
        preferred = stored > 0 ? stored : max(24, room - 60)
        moves = 0
        searching = false
        searched = false
        Log.info(String(format: "camera spacer: the camera covers %.0f to %.0f pt of the menu bar", span.lowerBound, span.upperBound))
        place()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func remove() {
        timer?.invalidate()
        timer = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        span = nil
        padding = nil
        reported = ""
    }

    private func place() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        UserDefaults.standard.set(preferred, forKey: Self.positionKey)
        let new = NSStatusBar.system.statusItem(withLength: Self.startLength)
        new.autosaveName = Self.name
        new.button?.isEnabled = false
        new.button?.setAccessibilityLabel("Space kept clear for the camera")
        item = new
        padding = nil
        placedAt = Date()
    }

    private func tick() {
        // The menu bar needs a moment to lay out an item that has just moved.
        guard let item, let span, Date().timeIntervalSince(placedAt) > 0.8,
              let window = item.button?.window, let screen = window.screen, window.frame.width > 0 else { return }
        // The laptop panel has its own rules around its camera.
        if let builtin = Displays.builtin(), Displays.screen(for: builtin) == screen { return }
        if padding == nil, item.length == Self.startLength {
            padding = min(max(Double(window.frame.width - item.length), 0), 40)
        }
        guard let padding else { return }

        let rightGap = Double(screen.frame.maxX - window.frame.maxX)
        let spare = (desktopWidth - span.upperBound) - rightGap
        switch CameraGap.step(rightGap: rightGap, desktopWidth: desktopWidth, span: span) {
        case .moveRight(let distance):
            if searching {
                // This try put an icon under the camera.
                high = preferred
                probe(spare: 0)
                return
            }
            // Bursts are capped, so a menu bar that cannot be satisfied does
            // not make the icons jump for ever.
            if Date().timeIntervalSince(placedAt) > 20 { moves = 0 }
            guard moves < 8, preferred > 0 else {
                report("camera spacer: too many icons to the right of the camera; some stay behind it")
                return
            }
            moves += 1
            searched = false
            preferred = max(0, preferred - distance - 12)
            place()
        case .widen(let width):
            if searching {
                // Good, whether or not the item changed places.
                low = preferred
                if abs(rightGap - lowGap) > 0.5 { lowGap = rightGap }
                if spare > Self.worthAnIcon {
                    probe(spare: spare)
                    return
                }
                endSearch()
            } else if !searched {
                searched = true
                let settled = UserDefaults.standard.object(forKey: Self.settledKey) as? Double
                if spare > Self.worthAnIcon, settled.map({ abs($0 - spare) > 30 }) ?? true {
                    // Room for another icon to the right of the camera.
                    searching = true
                    probes = 0
                    low = preferred
                    high = nil
                    lowGap = rightGap
                    probe(spare: spare)
                    return
                }
            }
            if UserDefaults.standard.double(forKey: Self.savedKey) != preferred {
                UserDefaults.standard.set(preferred, forKey: Self.savedKey)
            }
            let length = CGFloat(max(1, width - padding).rounded())
            if abs(item.length - length) > 0.5 { item.length = length }
            report(String(
                format: "camera spacer in place: icons end at %.0f pt and start again at %.0f pt",
                desktopWidth - rightGap - width, desktopWidth - rightGap
            ))
        }
    }

    /// Tries a place further left: halfway to the nearest known bad place,
    /// or a step into the spare room when none is known yet.
    private func probe(spare: Double) {
        probes += 1
        if probes > Self.searchLimit || (high.map { $0 - low < 6 } ?? false) {
            endSearch()
            return
        }
        preferred = high.map { (low + $0) / 2 } ?? low + max(24, spare)
        place()
    }

    private func endSearch() {
        searching = false
        if preferred != low {
            preferred = low
            place()
        }
        UserDefaults.standard.set((desktopWidth - (span?.upperBound ?? 0)) - lowGap, forKey: Self.settledKey)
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
