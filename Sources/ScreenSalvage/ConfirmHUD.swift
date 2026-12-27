import Cocoa

/// Appears on the new working desktop right after it is switched on. If the
/// person cannot see it, they cannot press Keep, and the Mac goes back to its
/// full screen when the time runs out.
final class ConfirmHUD: NSObject {
    private var panel: FloatingPanel?
    private let countdown = NSTextField(labelWithString: "")
    private let bar = CALayer()
    private var timer: Timer?
    private var remaining: Int
    private var closed = false
    private let onKeep: () -> Void
    private let onRevert: () -> Void
    private let onAdjust: () -> Void

    init(screen: NSScreen, seconds: Int, onKeep: @escaping () -> Void, onRevert: @escaping () -> Void, onAdjust: @escaping () -> Void) {
        remaining = seconds
        self.onKeep = onKeep
        self.onRevert = onRevert
        self.onAdjust = onAdjust
        super.init()

        let width: CGFloat = 440
        let inner = width - 48
        let title = Card.label("Can you see the whole desktop?", size: 17, weight: .semibold)
        let body = Card.label("Check for the Apple menu at the top left and the Dock at the bottom.", size: 13, color: Palette.inkSecondary, wraps: inner)

        let track = NSView()
        track.wantsLayer = true
        track.layer?.backgroundColor = NSColor(white: 1, alpha: 0.12).cgColor
        track.layer?.cornerRadius = 1.5
        track.layer?.masksToBounds = true
        bar.backgroundColor = Palette.frame.cgColor
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        track.layer?.addSublayer(bar)

        countdown.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countdown.textColor = Palette.inkSecondary

        let adjust = Card.plainButton("Adjust\u{2026}", target: self, action: #selector(adjustPressed))
        let keep = Card.primaryButton("Keep It", target: self, action: #selector(keepPressed))
        // Return only starts to count after a moment, so a key press meant for
        // another app cannot confirm a layout nobody has looked at.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak keep] in keep?.keyEquivalent = "\r" }
        let buttons = NSStackView(views: [countdown, NSView(), adjust, keep])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.distribution = .fill
        buttons.spacing = 10

        let footnote = Card.label("\u{2303}\u{2325}\u{2318} Esc switches ScreenSalvage off at any time.", size: 11, color: Palette.inkTertiary)

        let stack = NSStackView(views: [title, body, track, buttons, footnote])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(18, after: body)
        stack.setCustomSpacing(14, after: track)
        stack.setCustomSpacing(12, after: buttons)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 16, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let background = Card.background()
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            track.widthAnchor.constraint(equalToConstant: inner),
            track.heightAnchor.constraint(equalToConstant: 3),
            buttons.widthAnchor.constraint(equalToConstant: inner),
        ])

        let panel = FloatingPanel(content: background, size: NSSize(width: width, height: stack.fittingSize.height))
        panel.onEscape = { [weak self] in self?.finish(self?.onRevert) }
        panel.centre(in: screen.visibleFrame)
        self.panel = panel

        updateCountdown()
        bar.frame = CGRect(x: 0, y: 0, width: inner, height: 3)
        let drain = CABasicAnimation(keyPath: "bounds.size.width")
        drain.fromValue = inner
        drain.toValue = 0
        drain.duration = CFTimeInterval(seconds)
        drain.timingFunction = CAMediaTimingFunction(name: .linear)
        drain.fillMode = .forwards
        drain.isRemovedOnCompletion = false
        bar.add(drain, forKey: "drain")

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func updateCountdown() {
        countdown.stringValue = "Back to the full screen in \(remaining) s"
    }

    private func tick() {
        remaining -= 1
        if remaining <= 0 {
            finish(onRevert)
        } else {
            updateCountdown()
        }
    }

    @objc private func keepPressed() { finish(onKeep) }
    @objc private func adjustPressed() { finish(onAdjust) }

    private func finish(_ action: (() -> Void)?) {
        guard !closed else { return }
        close()
        action?()
    }

    func close() {
        closed = true
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
