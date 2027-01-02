import Cocoa

/// The look shared by every floating panel: dark glass, one hairline edge.
enum Card {
    static func background(cornerRadius: CGFloat = 16) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = Palette.hairline.cgColor
        // A steady dark tint, so text reads the same over any wallpaper.
        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(white: 0, alpha: 0.34).cgColor
        tint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tint)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tint.topAnchor.constraint(equalTo: view.topAnchor),
            tint.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        return view
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = Palette.ink, wraps: CGFloat? = nil) -> NSTextField {
        let field = wraps == nil ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        if let wraps { field.preferredMaxLayoutWidth = wraps }
        return field
    }

    /// The one filled button on a panel.
    static func primaryButton(_ title: String, target: AnyObject, action: Selector, compact: Bool = false) -> NSButton {
        AccentButton(title: title, target: target, action: action, compact: compact)
    }

    static func plainButton(_ title: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .large
        return button
    }
}

/// A filled amber button. It draws itself, so it looks the same whether or
/// not its window is the active one.
final class AccentButton: NSButton {
    private let compact: Bool

    init(title: String, target: AnyObject, action: Selector, compact: Bool) {
        self.compact = compact
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = compact ? 6 : 7
        layer?.backgroundColor = Palette.frame.cgColor
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor(white: 0, alpha: 0.88),
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        ])
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(attributedTitle.size().width) + (compact ? 24 : 32), height: compact ? 24 : 30)
    }

    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.38 }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        layer?.opacity = 0.78
        super.mouseDown(with: event)
        layer?.opacity = 1
    }
}

/// A floating panel that takes clicks without pulling the app to the front,
/// so it keeps working while System Settings is in front of it.
final class FloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(content: NSView, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .modalPanel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        canHide = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
        contentView = content
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    func centre(in rect: NSRect) {
        setFrameOrigin(NSPoint(x: (rect.midX - frame.width / 2).rounded(), y: (rect.midY - frame.height / 2).rounded()))
    }
}

enum SystemSettings {
    static func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// One permission: a tick or an empty ring, what it is for, and a button.
private final class PermissionRow: NSStackView {
    private let status = NSImageView()
    private let button: NSButton
    private let done = Card.label("Allowed", size: 12, weight: .medium, color: Palette.frame)

    init(title: String, detail: String, target: AnyObject, action: Selector) {
        button = NSButton(title: "Open Settings", target: target, action: action)
        button.bezelStyle = .rounded
        super.init(frame: .zero)
        status.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        status.setContentHuggingPriority(.required, for: .horizontal)
        let text = NSStackView(views: [
            Card.label(title, size: 13, weight: .semibold),
            Card.label(detail, size: 12, color: Palette.inkSecondary, wraps: 250),
        ])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        done.isHidden = true
        orientation = .horizontal
        alignment = .centerY
        spacing = 12
        distribution = .fill
        addArrangedSubview(status)
        addArrangedSubview(text)
        addArrangedSubview(NSView())
        addArrangedSubview(button)
        addArrangedSubview(done)
        set(granted: false)
    }

    required init?(coder: NSCoder) { nil }

    func set(granted: Bool) {
        status.image = NSImage(systemSymbolName: granted ? "checkmark.circle.fill" : "circle", accessibilityDescription: granted ? "Allowed" : "Not allowed yet")
        status.contentTintColor = granted ? Palette.frame : Palette.inkTertiary
        button.isHidden = granted
        done.isHidden = !granted
    }
}

/// The one-time setup: the two macOS permissions, with live ticks.
final class SetupPanel: NSObject {
    private var panel: FloatingPanel?
    private var screenRow: PermissionRow?
    private var accessRow: PermissionRow?
    private var continueButton: NSButton?
    private var timer: Timer?
    private var finished = false
    private let onContinue: () -> Void
    private let onCancel: () -> Void

    init(centredIn anchor: NSRect, onContinue: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onContinue = onContinue
        self.onCancel = onCancel
        super.init()

        let width: CGFloat = 460
        let title = Card.label("Two permissions, asked once", size: 17, weight: .semibold)
        let body = Card.label("macOS guards both of these. Switch ScreenSalvage on in each list.", size: 13, color: Palette.inkSecondary, wraps: width - 48)
        let screenRow = PermissionRow(
            title: "Screen & System Audio Recording",
            detail: "Redraws your desktop inside the frame. Nothing is saved or sent.",
            target: self,
            action: #selector(openScreenRecording)
        )
        let accessRow = PermissionRow(
            title: "Accessibility",
            detail: "Moves your open windows into the frame.",
            target: self,
            action: #selector(openAccessibility)
        )
        let footnote = Card.label("If macOS asks you to quit and reopen ScreenSalvage, do that. It carries on from here.", size: 11, color: Palette.inkTertiary, wraps: width - 48)

        let cancel = Card.plainButton("Not Now", target: self, action: #selector(cancelPressed))
        let proceed = Card.primaryButton("Continue", target: self, action: #selector(continuePressed))
        proceed.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, NSView(), proceed])
        buttons.orientation = .horizontal
        buttons.distribution = .fill

        let stack = NSStackView(views: [title, body, screenRow, accessRow, footnote, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(20, after: body)
        stack.setCustomSpacing(16, after: screenRow)
        stack.setCustomSpacing(18, after: accessRow)
        stack.setCustomSpacing(18, after: footnote)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let background = Card.background()
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            screenRow.widthAnchor.constraint(equalToConstant: width - 48),
            accessRow.widthAnchor.constraint(equalToConstant: width - 48),
            buttons.widthAnchor.constraint(equalToConstant: width - 48),
        ])

        let panel = FloatingPanel(content: background, size: NSSize(width: width, height: stack.fittingSize.height))
        panel.onEscape = { [weak self] in self?.finish(proceed: false) }
        panel.centre(in: anchor)
        self.panel = panel
        self.screenRow = screenRow
        self.accessRow = accessRow
        self.continueButton = proceed

        refresh()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        let access = AXIsProcessTrusted()
        screenRow?.set(granted: screen)
        accessRow?.set(granted: access)
        // The first permission is required. The second can be given later.
        continueButton?.isEnabled = screen
        if screen && access { finish(proceed: true) }
    }

    @objc private func openScreenRecording() {
        // Adds ScreenSalvage to the list, and shows the macOS prompt the first time.
        CGRequestScreenCaptureAccess()
        SystemSettings.open("Privacy_ScreenCapture")
    }

    @objc private func openAccessibility() {
        WindowGatherer.requestTrust()
        SystemSettings.open("Privacy_Accessibility")
    }

    @objc private func continuePressed() { finish(proceed: true) }
    @objc private func cancelPressed() { finish(proceed: false) }

    private func finish(proceed: Bool) {
        guard !finished else { return }
        close()
        if proceed { onContinue() } else { onCancel() }
    }

    func close() {
        finished = true
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
    }
}

/// A short message with one button, or a question with two. It never blocks
/// the app, so the shortcut and the menu keep working while it is up.
final class NoticePanel: NSObject {
    private var panel: FloatingPanel?
    private let onAccept: (() -> Void)?
    private let onClose: () -> Void
    private var statusLabel: NSTextField?

    /// `decline` adds a second, plain button, and `status` a line that can
    /// change while the notice is up. `onAccept` runs when the filled button
    /// is pressed. `onClose` runs when the person closes the notice any other
    /// way, or presses the filled button of a notice without `onAccept`.
    init(
        title: String,
        detail: String,
        status: String? = nil,
        accept: String = "OK",
        decline: String? = nil,
        quiet: Bool = false,
        centredIn anchor: NSRect,
        onAccept: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.onAccept = onAccept
        self.onClose = onClose
        super.init()

        let width: CGFloat = 400
        let heading = Card.label(title, size: 15, weight: .semibold, wraps: width - 48)
        let body = Card.label(detail, size: 13, color: Palette.inkSecondary, wraps: width - 48)
        let ok = Card.primaryButton(accept, target: self, action: #selector(okPressed))
        // Return only works on a notice that has the keyboard on purpose.
        if decline == nil, !quiet { ok.keyEquivalent = "\r" }
        var row: [NSView] = [NSView(), ok]
        if let decline {
            row.insert(Card.plainButton(decline, target: self, action: #selector(declinePressed)), at: 1)
        }
        let buttons = NSStackView(views: row)
        buttons.orientation = .horizontal
        buttons.distribution = .fill

        let stack = NSStackView(views: [heading, body, buttons])
        if let status {
            let label = Card.label(status, size: 12, color: Palette.inkSecondary)
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            buttons.insertArrangedSubview(label, at: 0)
            buttons.alignment = .centerY
            statusLabel = label
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.setCustomSpacing(6, after: heading)
        stack.setCustomSpacing(18, after: body)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 18, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let background = Card.background()
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            buttons.widthAnchor.constraint(equalToConstant: width - 48),
        ])

        let panel = FloatingPanel(content: background, size: NSSize(width: width, height: stack.fittingSize.height))
        panel.onEscape = { [weak self] in self?.declinePressed() }
        panel.centre(in: anchor)
        self.panel = panel
        if decline == nil, !quiet {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            // It can wait: it must not take the keyboard from other work.
            panel.orderFrontRegardless()
        }
    }

    @objc private func okPressed() {
        guard panel != nil else { return }
        close()
        // What `onAccept` does may put up the next notice, so nothing follows it.
        if let onAccept { onAccept() } else { onClose() }
    }

    func update(status: String) {
        statusLabel?.stringValue = status
    }

    @objc private func declinePressed() {
        guard panel != nil else { return }
        close()
        onClose()
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// A small notice at the top of the working desktop: some windows are still
/// on the hidden panel and need the Accessibility permission to come over.
final class StrayBanner: NSObject {
    private var panel: FloatingPanel?
    private let message = Card.label("", size: 13, weight: .medium)
    private var bringButton: NSButton?
    private var waiting = false
    private var count = 0
    private let onBring: () -> Void
    private let onDismiss: () -> Void

    init(screen: NSScreen, count: Int, onBring: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onBring = onBring
        self.onDismiss = onDismiss
        super.init()

        let bring = Card.primaryButton("Bring Them Here", target: self, action: #selector(bringPressed), compact: true)
        let dismiss = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss") ?? NSImage(), target: self, action: #selector(dismissPressed))
        dismiss.isBordered = false
        dismiss.contentTintColor = Palette.inkTertiary
        let stack = NSStackView(views: [message, bring, dismiss])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let background = Card.background(cornerRadius: 12)
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        bringButton = bring
        self.count = count
        updateText()

        let panel = FloatingPanel(content: background, size: stack.fittingSize)
        panel.level = .floating
        self.panel = panel
        place(on: screen)
        panel.orderFrontRegardless()
    }

    private func place(on screen: NSScreen) {
        guard let panel else { return }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: (visible.midX - panel.frame.width / 2).rounded(), y: (visible.maxY - panel.frame.height - 14).rounded()))
    }

    private func updateText() {
        if waiting {
            message.stringValue = "Switch ScreenSalvage on under Accessibility. The windows then move by themselves."
        } else {
            message.stringValue = count == 1
                ? "1 window is still on the full screen."
                : "\(count) windows are still on the full screen."
        }
        bringButton?.isHidden = waiting
        if let bringButton {
            bringButton.attributedTitle = NSAttributedString(
                string: count == 1 ? "Bring It Here" : "Bring Them Here",
                attributes: bringButton.attributedTitle.attributes(at: 0, effectiveRange: nil)
            )
            bringButton.invalidateIntrinsicContentSize()
        }
        if let panel, let content = panel.contentView, let screen = panel.screen {
            panel.setContentSize(content.fittingSize)
            place(on: screen)
        }
    }

    func update(count: Int) {
        guard count != self.count else { return }
        self.count = count
        updateText()
    }

    @objc private func bringPressed() {
        waiting = true
        updateText()
        onBring()
    }

    @objc private func dismissPressed() {
        close()
        onDismiss()
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}
