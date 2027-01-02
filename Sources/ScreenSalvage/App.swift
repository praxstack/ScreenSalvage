import Carbon.HIToolbox
import Cocoa
import SalvageCore
import ServiceManagement

/// Command-line switches. The app needs none of them; they exist for checks.
struct LaunchOptions {
    var probe = false
    var probeVirtual = false
    var probeStream = false
    var probeSpare: TimeInterval?
    var sibling = false
    var test = false
    var crop = false
    var turnOn = false
    var noConfirm = false
    var setup = false
    var takeOver = false
    /// Starts without switching on.
    var stayOff = false
    /// For checks: the signature of a layout that counts as confirmed earlier.
    var confirmed: String?
    var ignoreLock = false
    /// `--login on|off|status`: sets or shows start at login, then exits.
    var login: String?
    var failFirst = 0
    var confirmSeconds: Int?
    var census = false
    var autoQuit: TimeInterval?
    var margins: Margins?
    var textSize: TextSize?

    init(arguments: [String]) {
        var index = 1
        func value() -> String? {
            index += 1
            return index < arguments.count ? arguments[index] : nil
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--probe": probe = true
            case "--probe-virtual": probeVirtual = true
            case "--probe-stream": probeStream = true
            case "--probe-spare": probeSpare = value().flatMap(TimeInterval.init)
            case "--sibling": sibling = true
            case "--test": test = true
            case "--crop": crop = true
            case "--on": turnOn = true
            case "--no-confirm": noConfirm = true
            case "--setup": setup = true
            case "--take-over": takeOver = true
            case "--stay-off": stayOff = true
            case "--ignore-lock": ignoreLock = true
            case "--login": login = value() ?? "status"
            case "--fail-first": failFirst = value().flatMap(Int.init) ?? 0
            case "--confirm-seconds": confirmSeconds = value().flatMap(Int.init)
            case "--census": census = true
            case "--auto-quit": autoQuit = value().flatMap(TimeInterval.init)
            case "--margins":
                let parts = (value() ?? "").split(separator: ",").compactMap { Int($0) }
                if parts.count == 4 { margins = Margins(left: parts[0], right: parts[1], top: parts[2], bottom: parts[3]) }
            case "--confirmed": confirmed = value()
            case "--text-size":
                textSize = value().flatMap(Int.init).flatMap(TextSize.init(rawValue:))
            default: break
            }
            index += 1
        }
    }
}

/// A system-wide shortcut. Uses the Carbon hot key service, which needs no permission.
final class HotKey {
    private var hotKey: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, context, &handlerRef)
        guard installed == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x5353_4C56), id: 1)
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &hotKey) == noErr else {
            return nil
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let options: LaunchOptions
    private let session = SalvageSession()
    private let crop = CropController()
    private var statusItem: NSStatusItem?
    private let cameraSpacer = CameraSpacer()
    private var hotKey: HotKey?
    private var signals: [DispatchSourceSignal] = []
    private var setup: SetupPanel?
    private var strayBanner: StrayBanner?
    private var notice: NoticePanel?
    private let hangWatch = HangWatch()
    private var activity: NSObjectProtocol?
    /// Set when the app has died on every recent start and stays off for now.
    private var holdOff = false
    private var stayOff = false
    private var strayNoticeDismissed = false
    /// Runs while the working area is about to come back by itself after a
    /// stop from the macOS screen sharing menu.
    private var comeBackTimer: Timer?
    private var comeBackLeft = 0
    /// A notice that came up during the countdown and waits for its end.
    private var afterComeBack: (() -> Void)?
    /// Asked to come back that way, but not on yet: a lock can hold it up.
    private var comingBack = false
    /// When the working area last came back that way.
    private var lastComeBack: Date?
    /// An ordinary copy is about to take over from this one.
    private var handingOver = false

    init(options: LaunchOptions) {
        self.options = options
    }

    /// Automated runs must never stop on a dialog.
    private var headless: Bool { options.autoQuit != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        stayOff = options.stayOff
        if options.test {
            Settings.shared = Settings(suite: "local.screensalvage.test")
            if let margins = options.margins { Settings.shared.margins = margins }
            if let textSize = options.textSize { Settings.shared.textSize = textSize }
            if let confirmed = options.confirmed { Settings.shared.confirmedSignature = confirmed }
        } else {
            guard settleInstances() else {
                exit(0)
            }
            // A crash, a kill or a power cut leaves "ended cleanly" false.
            let settings = Settings.shared
            // The last run may have ended while a new area was being tried.
            // During setup macOS restarts the app before it could be shown.
            if !settings.setupInProgress { settings.returnToConfirmed() }
            // Written by the copy this one took over from, if it was off.
            if options.takeOver, settings.stayOffOnce { stayOff = true }
            settings.stayOffOnce = false
            let verdict = CrashLoop.record(
                previousEndedCleanly: settings.endedCleanly,
                recent: settings.uncleanStarts,
                now: Date().timeIntervalSince1970
            )
            settings.uncleanStarts = verdict.recent
            settings.endedCleanly = false
            holdOff = verdict.holdOff
            Log.info("started (\(LoginAgent.isManaged ? "by launchd" : "by hand"), start at login \(LoginAgent.isEnabled ? "on" : "off"))")
        }

        // App Nap would slow the timers that keep the picture and the watchdog going.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Drawing the desktop")
        hangWatch.start()
        session.injectedFailures = options.test ? options.failFirst : 0
        session.ignoreLock = options.test && options.ignoreLock

        session.skipConfirm = options.noConfirm
        session.logCensus = options.census
        if options.test, let seconds = options.confirmSeconds { session.confirmSeconds = seconds }
        session.onChange = { [weak self] in
            guard let self else { return }
            if self.comingBack, self.session.state == .on {
                self.comingBack = false
                self.lastComeBack = Date()
                Log.info("back on after the stop")
            }
            self.refreshStatusIcon()
            self.syncCameraSpacer()
        }
        // At once, not after the screens are back: until then the empty item
        // would show in the laptop's own menu bar.
        session.onTeardown = { [weak self] in self?.cameraSpacer.remove() }
        session.onDependence = { [weak self] depends in self?.hangWatch.set(armed: depends) }
        session.onFailure = { [weak self] error in self?.report(error) }
        session.onAdjustRequested = { [weak self] in self?.showCrop() }
        session.onStrays = { [weak self] count in self?.straysChanged(count) }
        session.onHiddenWindow = { [weak self] name in
            self?.tell(
                "\(name) has a window you can't see here",
                detail: "It hides from screen capture, and it could not be moved into view. Press \u{2303}\u{2325}\u{2318} Esc to use it on the full screen, and again to come back.",
                quiet: true
            )
        }
        session.onSettled = { [weak self] in self?.settledIn() }
        session.onStoppedFromSystemMenu = { [weak self] confirmed in self?.stoppedFromSystemMenu(confirmed: confirmed) }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        // Off, so the items this app disables stay disabled.
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
        refreshStatusIcon()

        hotKey = HotKey(keyCode: kVK_Escape, modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            self?.toggle()
        }
        if hotKey == nil { Log.info("could not register the shortcut") }

        watch(SIGINT) { NSApp.terminate(nil) }
        watch(SIGTERM) { NSApp.terminate(nil) }
        if options.test {
            // Stand-ins for locking and unlocking the screen, for checks.
            watch(SIGUSR1) { [weak self] in self?.session.setLocked(true, standIn: true) }
            watch(SIGUSR2) { [weak self] in self?.session.setLocked(false) }
            // A stand-in for a stop from the macOS screen sharing menu.
            watch(SIGINFO) { [weak self] in self?.session.standInForSystemStop() }
            // A stand-in for a hang: the main thread stops for a minute.
            watch(SIGHUP) {
                Log.info("check run: blocking the main thread")
                sleep(60)
            }
        }

        if let seconds = options.autoQuit {
            Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                guard let self else { return }
                let stream = self.session.streamActivity
                Log.info("report: state=\(self.session.state) frames=\(self.session.frameCount) callbacks=\(stream.buffers) longest gap=\(String(format: "%.2f", stream.longestGap))s error=\(self.session.lastError ?? "none")")
                NSApp.terminate(nil)
            }
        }

        if holdOff {
            tell("ScreenSalvage is staying off for now", detail: "It stopped unexpectedly three times in a row. Switch it on from the menu bar icon, or with \u{2303}\u{2325}\u{2318} Esc, when you are ready.")
        } else if stayOff {
            Log.info("staying off, as before")
        } else if options.setup {
            showSetup()
        } else if options.crop || (Settings.shared.margins == nil && !options.turnOn) {
            showCrop()
        } else {
            turnOn()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Read as late as this, so that a last-moment Turn On counts.
        if handingOver { Settings.shared.stayOffOnce = !session.wanted && !session.held && comeBackTimer == nil }
        cancelComeBack()
        session.shutdown()
        if !options.test { Settings.shared.endedCleanly = true }
    }

    /// Makes sure one copy runs, and that it is the one launchd looks after
    /// when start-at-login is on. False means this copy should quit.
    private func settleInstances() -> Bool {
        let others = LoginAgent.otherInstances()
        if LoginAgent.isManaged || options.takeOver {
            // This copy takes over. Ask the others to quit, then make sure.
            if options.takeOver, LoginAgent.isEnabled {
                // Start at login is being switched off. Unregistering makes
                // launchd stop its copy, and stops it bringing that copy back.
                do { try LoginAgent.disable() } catch {
                    Log.info("could not switch start at login off: \(error.localizedDescription)")
                }
            }
            if LoginAgent.isManaged { others.forEach { $0.terminate() } }
            spin(timeout: 12, until: { LoginAgent.otherInstances().isEmpty })
            for app in LoginAgent.otherInstances() { app.forceTerminate() }
            spin(timeout: 3, until: { LoginAgent.otherInstances().isEmpty })
            return true
        }
        // Already running: the copy in the menu bar stays in charge.
        if !others.isEmpty { return false }
        // Opened by hand while start-at-login is on: let launchd run its copy,
        // because only that one is started again after a crash.
        if LoginAgent.isInstalled, LoginAgent.isEnabled, LoginAgent.start() {
            // launchd took the request. Leave only once its copy is really there.
            if spin(timeout: 6, until: { !LoginAgent.otherInstances().isEmpty }) { return false }
            Log.info("launchd did not start its copy; carrying on with this one")
        }
        return true
    }

    private func watch(_ number: Int32, _ handler: @escaping () -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler(handler: handler)
        source.resume()
        signals.append(source)
    }

    // MARK: Turning on

    /// Asks for what is missing first, then switches the working area on.
    private func turnOn(byItself: Bool = false) {
        cancelComeBack()
        comingBack = byItself
        closeNotice()
        strayNoticeDismissed = false
        let settings = Settings.shared
        let canDraw = CGPreflightScreenCaptureAccess()
        let offerAccess = !WindowGatherer.isTrusted && (!settings.offeredAccessibility || settings.setupInProgress)
        if !headless, !canDraw || offerAccess {
            showSetup()
        } else {
            session.turnOn()
        }
    }

    private func showSetup() {
        guard setup == nil else { return }
        let settings = Settings.shared
        settings.offeredAccessibility = true
        settings.setupInProgress = true
        setup = SetupPanel(
            centredIn: workingRect(),
            onContinue: { [weak self] in
                Settings.shared.setupInProgress = false
                self?.setup = nil
                self?.session.turnOn()
            },
            onCancel: { [weak self] in
                Settings.shared.setupInProgress = false
                self?.setup = nil
            }
        )
    }

    /// The part of the screen the person can see, in screen coordinates.
    /// Panels shown while the working area is off are centred here.
    private func workingRect() -> NSRect {
        let fallback = (session.desktopScreen ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        guard session.state == .off,
              let id = Displays.builtin(),
              let screen = Displays.screen(for: id),
              let panel = Displays.panelPixelSize(id) else { return fallback }
        let margins = SafeArea.clamp(
            Settings.shared.margins ?? Settings.defaultMargins(
                panel: panel,
                notch: Displays.notchStrip(id, panel: panel),
                pixelsPerInch: Displays.pixelsPerInch(id, panel: panel)
            ),
            panel: panel
        )
        let scale = CGFloat(panel.width) / screen.frame.width
        return NSRect(
            x: screen.frame.minX + CGFloat(margins.left) / scale,
            y: screen.frame.minY + CGFloat(margins.bottom) / scale,
            width: CGFloat(panel.width - margins.left - margins.right) / scale,
            height: CGFloat(panel.height - margins.top - margins.bottom) / scale
        )
    }

    // MARK: Actions

    @objc private func toggle() {
        if session.held {
            // The crop screen is up, or about to be. The shortcut closes it.
            crop.cancel()
            return
        }
        // Someone who cannot see the screen may well press the shortcut twice.
        // macOS hands over the second press only when the first has been dealt
        // with, so a press right after a switch off still means "off".
        let justSwitchedOff = Date().timeIntervalSince(session.lastSwitchOff) < 1.2
        if session.isBusy || justSwitchedOff || session.state == .on || session.wanted {
            if comeBackTimer != nil {
                // Off was asked for while it was about to come back.
                Log.info("staying off: that was asked for during the countdown")
                cancelComeBack()
                closeNotice()
            }
            session.turnOff()
        } else if Settings.shared.margins == nil {
            showCrop()
        } else {
            turnOn()
        }
    }

    @objc private func showCrop() {
        // A switch that is under way finishes first.
        session.whenIdle { [weak self] in self?.openCrop() }
    }

    private func openCrop() {
        guard !crop.isShowing else { return }
        // "Wanted" counts too: the session may be about to switch on by itself.
        // So does a stop that is about to be undone.
        let wasOn = session.state == .on || session.wanted || comeBackTimer != nil
        cancelComeBack()
        closeNotice()
        session.held = true
        if wasOn {
            session.turnOff()
            // Wait for the panel to be an ordinary full screen again.
            spin(timeout: 3, until: {
                guard let id = Displays.builtin(), let screen = Displays.screen(for: id) else { return false }
                return screen.frame.size == CGDisplayBounds(id).size
            })
        }
        let shown = crop.begin { [weak self] result in
            guard let self else { return }
            self.session.held = false
            if let result {
                Settings.shared.margins = result.margins
                Settings.shared.textSize = result.textSize
                self.turnOn()
            } else if wasOn {
                self.turnOn()
            }
        }
        if !shown {
            session.held = false
            if wasOn { session.turnOn() }
            tell("Open the MacBook lid first", detail: "ScreenSalvage frames the MacBook's own screen, and that screen is off right now.")
        }
    }

    @objc private func chooseTextSize(_ sender: NSMenuItem) {
        guard let size = TextSize(rawValue: sender.tag) else { return }
        Settings.shared.textSize = size
        session.restart()
    }

    @objc private func bringWindows() {
        if WindowGatherer.isTrusted {
            session.bringWindowsIntoView()
        } else {
            askForAccessibility()
        }
    }

    private func askForAccessibility() {
        WindowGatherer.requestTrust()
        SystemSettings.open("Privacy_Accessibility")
    }

    /// Runs each time the working area is on with a confirmed layout.
    private func settledIn() {
        let settings = Settings.shared
        guard !headless, LoginAgent.isInstalled else { return }
        if settings.announceLogin, LoginAgent.isEnabled {
            settings.announceLogin = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.tell(
                    "ScreenSalvage now starts when you log in",
                    detail: "It also starts again by itself if it ever stops unexpectedly. To switch this off, use Start at Login in the menu bar icon.",
                    quiet: true
                )
            }
            return
        }
        // With a damaged screen the working area is wanted from the moment of
        // login, so this is switched on once. After that it is the person's to change.
        guard !settings.offeredLogin, !LoginAgent.isEnabled else { return }
        settings.offeredLogin = true
        enableLoginAgent(announce: true)
    }

    private func enableLoginAgent(announce: Bool) {
        var failure: Error?
        do { try LoginAgent.enable() } catch { failure = error }
        // macOS reports a login item that was switched off in System Settings
        // as an error, so look at the status either way.
        if LoginAgent.needsApproval {
            tell("Allow ScreenSalvage to start at login", detail: "macOS wants your OK first. Switch ScreenSalvage on under Login Items & Extensions.")
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        if let failure {
            tell("Could not set ScreenSalvage to start at login", detail: failure.localizedDescription)
            return
        }
        Log.info("start at login switched on")
        Settings.shared.announceLogin = announce
        // launchd now starts its own copy, and that copy takes over from this
        // one. If it has not done so in a few seconds, ask for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if !LoginAgent.isManaged { LoginAgent.start() }
        }
    }

    @objc private func toggleLoginItem() {
        guard LoginAgent.isEnabled else {
            enableLoginAgent(announce: false)
            return
        }
        guard LoginAgent.isManaged else {
            do { try LoginAgent.disable() } catch {
                tell("Could not change the login setting", detail: error.localizedDescription)
            }
            return
        }
        // Switching it off makes launchd stop this copy. Start an ordinary
        // copy first, which waits for this one to go and then carries on.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--take-over"]
        handingOver = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error {
                    self.handingOver = false
                    self.tell("Could not change the login setting", detail: error.localizedDescription)
                    return
                }
                Log.info("start at login switched off; handing over to an ordinary copy")
                try? LoginAgent.disable()
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Messages

    private func report(_ error: SalvageError) {
        guard !headless else { return }
        if case .needsScreenRecording = error {
            showSetup()
        } else {
            tell("ScreenSalvage went back to the full screen", detail: error.message)
        }
    }

    /// `quiet` shows the notice without taking the keyboard from other work.
    private func tell(_ title: String, detail: String, quiet: Bool = false) {
        Log.info("notice: \(title). \(detail)")
        guard !headless else { return }
        // The countdown's notice holds "Stay Off", so it is not replaced.
        guard comeBackTimer == nil else {
            afterComeBack = { [weak self] in self?.tell(title, detail: detail, quiet: quiet) }
            return
        }
        closeNotice()
        notice = NoticePanel(title: title, detail: detail, quiet: quiet, centredIn: workingRect()) { [weak self] in
            self?.notice = nil
        }
    }

    /// A press on the stop button in that menu may be an accident, and it
    /// leaves the whole desktop on a damaged screen. So the working area comes
    /// back by itself unless the person says otherwise.
    private func stoppedFromSystemMenu(confirmed: Bool) {
        let sinceComeBack = lastComeBack.map { Date().timeIntervalSince($0) }
        let comesBack = StopReturn.comesBack(confirmed: confirmed, sinceLastReturn: sinceComeBack)
        cancelComeBack()
        closeNotice()
        Log.info("stopped from the screen sharing menu; \(comesBack ? "back on in \(StopReturn.delay) s" : "staying off")")
        if comesBack { startComeBack() }
        guard !headless else { return }
        notice = NoticePanel(
            title: "ScreenSalvage is switched off",
            detail: comesBack
                ? "The picture was stopped from the macOS screen sharing menu."
                : "The picture was stopped from the macOS screen sharing menu. You can also switch it back on with \u{2303}\u{2325}\u{2318} Esc.",
            status: comesBack ? comeBackText : nil,
            accept: "Turn Back On",
            decline: "Stay Off",
            quiet: true,
            centredIn: workingRect(),
            onAccept: { [weak self] in self?.turnOn() },
            onClose: { [weak self] in
                guard let self else { return }
                if self.comeBackTimer != nil { Log.info("staying off, as asked") }
                self.cancelComeBack()
                self.notice = nil
            }
        )
    }

    private var comeBackText: String { "Back on in \(comeBackLeft) s" }

    private func startComeBack() {
        comeBackLeft = StopReturn.delay
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.comeBackLeft -= 1
            guard self.comeBackLeft <= 0 else {
                self.notice?.update(status: self.comeBackText)
                return
            }
            Log.info("coming back on after the stop")
            self.turnOn(byItself: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        comeBackTimer = timer
    }

    private func cancelComeBack() {
        comeBackTimer?.invalidate()
        comeBackTimer = nil
        guard let next = afterComeBack else { return }
        afterComeBack = nil
        // The displays may be about to switch. The notice comes after that.
        DispatchQueue.main.async { [weak self] in self?.session.whenIdle(next) }
    }

    private func closeNotice() {
        notice?.close()
        notice = nil
    }

    /// Windows are stuck on the hidden panel and cannot be moved without Accessibility.
    private func straysChanged(_ count: Int) {
        if count == 0 || session.state != .on {
            strayBanner?.close()
            strayBanner = nil
            return
        }
        guard !session.isConfirming, !strayNoticeDismissed, !headless || options.test else { return }
        if let strayBanner {
            strayBanner.update(count: count)
        } else if let screen = session.desktopScreen {
            strayBanner = StrayBanner(
                screen: screen,
                count: count,
                onBring: { [weak self] in self?.askForAccessibility() },
                onDismiss: { [weak self] in
                    self?.strayNoticeDismissed = true
                    self?.strayBanner = nil
                }
            )
        }
    }

    // MARK: Menu bar

    /// Puts the empty menu bar item across the camera while the working area
    /// reaches up beside it, and takes it away otherwise.
    private func syncCameraSpacer() {
        guard session.state == .on, Settings.shared.keepCameraClear,
              let layout = session.layout, let span = Self.cameraSpan(for: layout) else {
            cameraSpacer.update(span: nil, desktopWidth: 0)
            return
        }
        cameraSpacer.update(span: span, desktopWidth: Double(layout.points.width))
    }

    /// The camera housing as a span of the working desktop's menu bar.
    static func cameraSpan(for layout: ActiveLayout) -> ClosedRange<Double>? {
        guard let id = Displays.builtin(), let screen = Displays.screen(for: id),
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX, screen.frame.width > 0 else { return nil }
        let scale = Double(layout.panel.width) / Double(screen.frame.width)
        let low = Int((Double(left.maxX - screen.frame.minX) * scale).rounded(.down))
        let high = Int((Double(right.minX - screen.frame.minX) * scale).rounded(.up))
        guard high > low else { return nil }
        return CameraGap.span(
            housing: low...high,
            stripHeight: Displays.notchStrip(id, panel: layout.panel),
            panel: layout.panel,
            margins: layout.margins,
            desktopWidth: layout.points.width
        )
    }

    @objc private func toggleCameraSpacer() {
        Settings.shared.keepCameraClear.toggle()
        syncCameraSpacer()
    }

    private func refreshStatusIcon() {
        let on = session.state == .on
        statusItem?.button?.image = Self.statusImage(on: on)
        statusItem?.button?.toolTip = on ? "ScreenSalvage is on" : "ScreenSalvage is off"
    }

    /// A small screen with the working area marked in its top right corner.
    private static func statusImage(on: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 15), flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let outer = NSBezierPath(roundedRect: rect.insetBy(dx: 1.2, dy: 1.7), xRadius: 2.6, yRadius: 2.6)
            outer.lineWidth = 1.3
            outer.stroke()
            let inner = NSBezierPath(roundedRect: NSRect(x: 6.6, y: 5.6, width: 9.8, height: 5.4), xRadius: 1, yRadius: 1)
            if on {
                inner.fill()
            } else {
                inner.lineWidth = 1
                inner.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let on = session.state == .on

        let headline: String
        if on, let layout = session.layout {
            headline = String(format: "On  \u{00B7}  %.1f\u{2033} working screen", layout.diagonalInches)
        } else if session.wanted {
            headline = "Waiting  \u{00B7}  switches on by itself"
        } else if comeBackTimer != nil {
            headline = "Off  \u{00B7}  back on in a moment"
        } else {
            headline = "Off  \u{00B7}  full screen"
        }
        let header = NSMenuItem(title: headline, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if !on, let error = session.lastError {
            let item = NSMenuItem(title: error, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        let toggleItem = NSMenuItem(title: on || session.wanted ? "Turn Off" : "Turn On", action: #selector(toggle), keyEquivalent: "\u{1b}")
        toggleItem.keyEquivalentModifierMask = [.control, .option, .command]
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        let adjust = NSMenuItem(title: "Adjust Area\u{2026}", action: #selector(showCrop), keyEquivalent: "")
        adjust.target = self
        menu.addItem(adjust)

        let sizeItem = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        sizeMenu.autoenablesItems = false
        let current = Settings.shared.textSize ?? .standard
        for size in TextSize.allCases {
            let item = NSMenuItem(title: size.title, action: #selector(chooseTextSize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = size.rawValue
            item.state = size == current ? .on : .off
            sizeMenu.addItem(item)
        }
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        let trusted = WindowGatherer.isTrusted
        let bring = NSMenuItem(
            title: trusted ? "Bring Windows Into View" : "Allow Moving Windows\u{2026}",
            action: #selector(bringWindows),
            keyEquivalent: ""
        )
        bring.target = self
        bring.isEnabled = on || !trusted
        menu.addItem(bring)
        // Only offered while the camera sits in front of the menu bar.
        if on, let layout = session.layout, Self.cameraSpan(for: layout) != nil {
            let camera = NSMenuItem(title: "Keep Icons Clear of the Camera", action: #selector(toggleCameraSpacer), keyEquivalent: "")
            camera.target = self
            camera.state = Settings.shared.keepCameraClear ? .on : .off
            menu.addItem(camera)
        }
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Start at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = LoginAgent.isEnabled ? .on : .off
        // Only offered once a layout has been confirmed as fully visible.
        // Not while adjusting: the copy taking over could not carry that on.
        login.isEnabled = !session.held && LoginAgent.isInstalled && (Settings.shared.confirmedSignature != nil || login.state == .on)
        if !LoginAgent.isInstalled { login.toolTip = "Move ScreenSalvage to the Applications folder first" }
        menu.addItem(login)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ScreenSalvage", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }
}

enum Probe {
    /// Captures a spare display on which nothing moves, and prints how often
    /// the stream calls back. The stall check in the session relies on this.
    static func stillStream() {
        guard let display = VirtualDisplay(points: PixelSize(width: 1696, height: 826), millimetres: CGSize(width: 288, height: 140)) else {
            print("virtual display was not created")
            return
        }
        spin(timeout: 1.5)
        let capture = Capture()
        final class Counter { var frames = 0 }
        let counter = Counter()
        capture.onFrame = { _ in DispatchQueue.main.async { counter.frames += 1 } }
        Task {
            do {
                try await capture.start(displayID: display.id, pixelWidth: 3392, pixelHeight: 1652)
            } catch {
                print("capture failed: \(error.localizedDescription)")
            }
        }
        for seconds in [4, 8, 12, 16, 20] {
            spin(timeout: 4)
            let activity = capture.activity
            print(String(format: "t=%ds pictures=%d callbacks=%d longest gap=%.2fs silent for=%.2fs", seconds, counter.frames, activity.buffers, activity.longestGap, capture.silence))
        }
        // The same sign-of-life request the app makes when a stream goes quiet.
        let quiet = capture.silence
        let before = counter.frames
        if let screen = Displays.screen(for: display.id) {
            let pulse = PulseWindow(on: screen.frame)
            pulse.orderFrontRegardless()
            spin(timeout: 0.3)
            pulse.beat()
            spin(timeout: 1.5)
            print(String(format: "poke after %.1fs of quiet: pictures +%d, silent for=%.2fs", quiet, counter.frames - before, capture.silence))
            pulse.orderOut(nil)
        } else {
            print("poke: no screen for the spare display")
        }
        capture.stop()
        spin(timeout: 0.5)
    }

    /// Keeps an extra display online for a while, as if a monitor had been
    /// plugged in and pulled out again. With `sibling` it carries the mark of
    /// ScreenSalvage CX.
    static func spareDisplay(seconds: TimeInterval, sibling: Bool) {
        guard let display = VirtualDisplay(
            points: PixelSize(width: 1280, height: 720),
            millimetres: CGSize(width: 300, height: 170),
            product: sibling ? 0x4358 : 0x5350
        ) else {
            print("spare display was not created")
            return
        }
        print("spare display #\(display.id) online for \(Int(seconds)) s")
        spin(timeout: seconds)
        print("spare display going away")
    }

    /// Creates a virtual display for a moment and lists the modes macOS gives it.
    static func virtualModes() {
        guard let display = VirtualDisplay(points: PixelSize(width: 1696, height: 826), millimetres: CGSize(width: 288, height: 140)) else {
            print("virtual display was not created")
            return
        }
        let started = Date()
        for _ in 0..<8 {
            let modes = Displays.modes(display.id)
            let current = CGDisplayCopyDisplayMode(display.id)
            print(String(format: "t=%.2f online=%d modes=%d hidpi=%@ current=%@", Date().timeIntervalSince(started), CGDisplayIsOnline(display.id), modes.count, display.hiDPIMode() == nil ? "no" : "yes", current.map { "\($0.width)x\($0.height)/\($0.pixelWidth)" } ?? "nil"))
            spin(timeout: 0.25)
        }
        print("virtual #\(display.id) online=\(CGDisplayIsOnline(display.id)) bounds=\(CGDisplayBounds(display.id))")
        if let current = CGDisplayCopyDisplayMode(display.id) {
            print("current: \(current.width)x\(current.height) px \(current.pixelWidth)x\(current.pixelHeight)")
        }
        for mode in Displays.modes(display.id) {
            print("  mode \(mode.width)x\(mode.height) px \(mode.pixelWidth)x\(mode.pixelHeight) @\(mode.refreshRate) usable=\(mode.isUsableForDesktopGUI())")
        }
        if let space = CGDisplayCopyColorSpace(display.id).name { print("colour space: \(space)") } else { print("colour space: unnamed") }
    }

    /// Prints what the app would do, and changes nothing.
    static func run() {
        print("displays: \(Displays.describe())")
        print("displays asleep: \(Displays.areAsleep())")
        print("screen locked: \(SalvageSession.screenIsLocked())")
        print("screen recording allowed: \(CGPreflightScreenCaptureAccess()), accessibility allowed: \(AXIsProcessTrusted())")
        guard let id = Displays.builtin() else {
            print("no built-in display online")
            return
        }
        guard let panel = Displays.panelPixelSize(id) else {
            print("could not read the panel size")
            return
        }
        let native = Displays.nativeHiDPIMode(id, panel: panel)
        let notch = Displays.notchStrip(id, panel: panel)
        let ppi = Displays.pixelsPerInch(id, panel: panel)
        print("panel: \(panel.width)x\(panel.height)px, \(String(format: "%.1f", ppi)) ppi, notch strip \(notch)px")
        print("native mode: \(native.map { "\($0.width)x\($0.height)pt" } ?? "not found")")
        let margins = Settings.defaultMargins(panel: panel, notch: notch, pixelsPerInch: ppi)
        let safe = SafeArea.rect(panel: panel, margins: margins)
        print("default crop: left \(margins.left) right \(margins.right) top \(margins.top) bottom \(margins.bottom) -> \(safe.width)x\(safe.height)px")
        for size in TextSize.allCases {
            let points = SafeArea.virtualPointSize(safe: safe, density: size.density)
            print("  \(size.title): desktop \(points.width)x\(points.height)pt")
        }
        guard let native else { return }
        let others = Displays.online().filter { $0 != id }.map { DisplayBox(id: $0, frame: CGDisplayBounds($0)) }
        let points = SafeArea.virtualPointSize(safe: safe, density: TextSize.moreRoom.density)
        let plan = Arrangement.plan(
            builtinOld: CGDisplayBounds(id),
            builtinNewSize: CGSize(width: native.width, height: native.height),
            others: others,
            virtualSize: CGSize(width: points.width, height: points.height)
        )
        print("planned layout: desktop at (0,0), panel at (\(Int(plan.builtinOrigin.x)),\(Int(plan.builtinOrigin.y))), others \(plan.others.map { "#\($0.key) at (\(Int($0.value.x)),\(Int($0.value.y)))" })")
    }
}
