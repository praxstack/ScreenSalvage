import Cocoa
import CoreMedia
import CVirtualDisplay
import SalvageCore
import ScreenCaptureKit

/// A desktop that exists only in software. macOS treats it as a real monitor.
final class VirtualDisplay {
    private let display: CGVirtualDisplay
    let points: PixelSize

    var id: CGDirectDisplayID { display.displayID }

    /// `product` is this app's own mark. Check runs pass another to stand in
    /// for a different app's display.
    init?(points: PixelSize, millimetres: CGSize, product: UInt32 = 0x4C56) {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = "ScreenSalvage"
        descriptor.maxPixelsWide = UInt32(points.width * 2)
        descriptor.maxPixelsHigh = UInt32(points.height * 2)
        descriptor.sizeInMillimeters = millimetres
        descriptor.vendorID = 0x5353
        descriptor.productID = product
        // A different size gets a different identity, so macOS does not apply
        // settings it remembered for another crop.
        descriptor.serialNum = UInt32(truncatingIfNeeded: points.width &* 10_000 &+ points.height)
        // Wide-gamut primaries, close to the MacBook panel's own.
        descriptor.redPrimary = CGPoint(x: 0.6797, y: 0.3203)
        descriptor.greenPrimary = CGPoint(x: 0.2559, y: 0.6983)
        descriptor.bluePrimary = CGPoint(x: 0.1494, y: 0.0557)
        descriptor.whitePoint = CGPoint(x: 0.3125, y: 0.3291)

        guard let display = CGVirtualDisplay(descriptor: descriptor) else { return nil }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [
            CGVirtualDisplayMode(width: UInt(points.width), height: UInt(points.height), refreshRate: 60),
        ]
        guard display.apply(settings), display.displayID != 0 else { return nil }
        self.display = display
        self.points = points
    }

    /// The Retina mode: `points` wide with twice as many pixels behind it.
    func hiDPIMode() -> CGDisplayMode? {
        Self.hiDPIMode(of: id, points: points)
    }

    static func hiDPIMode(of id: CGDirectDisplayID, points: PixelSize) -> CGDisplayMode? {
        Displays.modes(id).first {
            $0.width == points.width && $0.height == points.height && $0.pixelWidth == points.width * 2
        }
    }
}

/// Copies the virtual desktop's picture, frame by frame.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    enum Failure: Error { case displayNotFound }

    /// Called on the capture queue.
    var onFrame: ((IOSurfaceRef) -> Void)?
    /// Called when the stream ends without `stop()` having been called.
    var onStopped: ((Error?) -> Void)?

    private var stream: SCStream?
    private var stopped = false
    private let lock = NSLock()
    private var lastBuffer = Date()
    private var bufferCount = 0
    private var longestGap: TimeInterval = 0

    /// Seconds since ScreenCaptureKit last called back, with or without a new picture.
    var silence: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastBuffer)
    }

    /// How many times it called back, and the longest pause between two calls.
    var activity: (buffers: Int, longestGap: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        return (bufferCount, longestGap)
    }
    private let queue = DispatchQueue(label: "local.screensalvage.capture", qos: .userInteractive)

    func start(displayID: CGDirectDisplayID, pixelWidth: Int, pixelHeight: Int) async throws {
        var target: SCDisplay?
        for _ in 0..<15 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            target = content.displays.first { $0.displayID == displayID }
            if target != nil { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let display = target else { throw Failure.displayNotFound }

        let configuration = SCStreamConfiguration()
        configuration.width = pixelWidth
        configuration.height = pixelHeight
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = true
        configuration.queueDepth = 5
        configuration.capturesAudio = false

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        if stopped {
            try? await stream.stopCapture()
        } else {
            self.stream = stream
        }
    }

    func stop() {
        stopped = true
        let current = stream
        stream = nil
        current?.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen {
            let now = Date()
            lock.lock()
            if bufferCount > 0 { longestGap = max(longestGap, now.timeIntervalSince(lastBuffer)) }
            lastBuffer = now
            bufferCount += 1
            lock.unlock()
        }
        guard type == .screen, sampleBuffer.isValid,
              let buffer = sampleBuffer.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        onFrame?(surface)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        if !stopped { onStopped?(error) }
    }
}

/// A one-point window in a corner of the working desktop. Changing it makes
/// macOS draw that display again, and a live stream answers with a picture.
/// A still screen sends nothing for seconds on end, so this is how a quiet
/// stream is told apart from a dead one.
final class PulseWindow: NSWindow {
    private var flip = false

    init(on screenFrame: NSRect) {
        let spot = NSRect(x: screenFrame.minX, y: screenFrame.minY, width: 1, height: 1)
        super.init(contentRect: spot, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        canHide = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        view.wantsLayer = true
        contentView = view
        beat()
    }

    /// Too faint to see: two percent of white, then two percent of black.
    func beat() {
        flip.toggle()
        contentView?.layer?.backgroundColor = (flip ? NSColor.white : NSColor.black).withAlphaComponent(0.02).cgColor
    }
}

/// Covers the whole built-in panel in black and shows the virtual desktop in
/// the working rectangle. Clicks pass through it: the pointer lives on the
/// virtual desktop, and this window only shows its picture.
final class StreamWindow: NSWindow {
    private let streamLayer = CALayer()
    private var hasFrame = false

    init(screenFrame: NSRect, streamRect: NSRect) {
        super.init(contentRect: screenFrame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        // "Hide Others" must not take the picture away.
        canHide = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let view = NSView(frame: NSRect(origin: .zero, size: screenFrame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        streamLayer.contentsGravity = .resize
        streamLayer.minificationFilter = .linear
        streamLayer.magnificationFilter = .linear
        streamLayer.isOpaque = true
        streamLayer.opacity = 0
        streamLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        view.layer?.addSublayer(streamLayer)
        contentView = view
        place(screenFrame: screenFrame, streamRect: streamRect)
    }

    /// Cuts openings into the picture, through which the real windows below it
    /// show. In this window's own coordinates.
    func open(_ holes: [NSRect]) {
        guard let layer = contentView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // A clear window is only needed while there is something to see through it.
        isOpaque = holes.isEmpty
        backgroundColor = holes.isEmpty ? .black : .clear
        guard !holes.isEmpty else {
            layer.mask = nil
            return
        }
        let kept = CAShapeLayer()
        kept.frame = layer.bounds
        var path = CGPath(rect: layer.bounds, transform: nil)
        for hole in holes {
            let radius = min(10, hole.width / 2, hole.height / 2)
            path = path.subtracting(CGPath(roundedRect: hole, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        kept.path = path
        layer.mask = kept
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Borderless windows are normally kept below the menu bar. This one must cover it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func place(screenFrame: NSRect, streamRect: NSRect) {
        if frame != screenFrame { setFrame(screenFrame, display: true) }
        if streamLayer.frame != streamRect { streamLayer.frame = streamRect }
    }

    func show(_ surface: IOSurfaceRef) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        streamLayer.contents = surface
        CATransaction.commit()
        if !hasFrame {
            hasFrame = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.22
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            streamLayer.opacity = 1
            streamLayer.add(fade, forKey: "fadeIn")
        }
    }
}

enum SalvageError: Error {
    case needsScreenRecording
    case noBuiltinDisplay
    case noNativeMode
    case virtualDisplayFailed
    case configurationFailed(String)
    case captureFailed(String)
    case noPicture
    case otherAppActive

    /// Whether trying again can help. A missing permission needs the person.
    var isWorthRetrying: Bool {
        switch self {
        case .needsScreenRecording, .noBuiltinDisplay, .noNativeMode, .otherAppActive: return false
        default: return true
        }
    }

    var message: String {
        switch self {
        case .needsScreenRecording:
            return "Screen recording permission is off."
        case .noBuiltinDisplay:
            return "The MacBook's own screen is not available. Open the lid and try again."
        case .noNativeMode:
            return "Could not read the MacBook screen's resolution."
        case .virtualDisplayFailed:
            return "macOS did not create the working desktop."
        case .configurationFailed(let detail):
            return "macOS refused the new display layout (\(detail))."
        case .captureFailed(let detail):
            return "The desktop picture stopped (\(detail))."
        case .noPicture:
            return "No picture arrived from the working desktop."
        case .otherAppActive:
            return "ScreenSalvage CX is switched on, and two at once would fight over the screen. Switch that one off first."
        }
    }
}

/// Everything fixed about one activation.
struct ActiveLayout {
    let panel: PixelSize
    let margins: Margins
    let safe: PixelRect
    let points: PixelSize
    let signature: String
    let diagonalInches: Double
}

/// Turns the working area on and off, and keeps it honest: if anything goes
/// wrong, the Mac goes back to its ordinary full screen.
final class SalvageSession {
    enum State { case off, on }

    private(set) var state: State = .off
    private(set) var wanted = false
    private(set) var lastError: String?
    private(set) var frameCount = 0
    private(set) var layout: ActiveLayout?

    var onChange: (() -> Void)?
    var onFailure: ((SalvageError) -> Void)?
    var onAdjustRequested: (() -> Void)?
    /// Called each time the working area is on with a layout the person has
    /// confirmed they can see.
    var onSettled: (() -> Void)?
    /// The picture was stopped from the macOS screen sharing menu. The value
    /// is false when the person had not yet confirmed the layout.
    var onStoppedFromSystemMenu: ((Bool) -> Void)?
    /// Skips the "can you see it?" check. Used by automated runs only.
    var skipConfirm = false
    /// How long the "can you see it?" check waits before going back.
    var confirmSeconds = 15
    /// Reports how many windows are stuck on the hidden panel and cannot be
    /// moved yet, because Accessibility is not allowed. Zero clears the notice.
    var onStrays: ((Int) -> Void)?
    /// A window hides from screen capture and its app would not let it be
    /// moved into view. Gives the app's name.
    var onHiddenWindow: ((String) -> Void)?
    var logCensus = false

    private var locked = false
    /// When the lock was announced, and whether a check run announced it.
    private var lockedSince: Date?
    private var lockIsStandIn = false
    private var asleep = false
    /// True while another user's session has the screen (fast user switching).
    private var sessionInactive = false
    private var failures: [Date] = []
    /// The arrangement read before this app last changed anything.
    private var home: Baseline?
    /// Set at a display change and honoured only for a short while after
    /// it: later on, the arrangement macOS reports is the settled one.
    private var replanUntil: Date?
    private var replanning: Bool { replanUntil.map { Date() < $0 } ?? false }
    /// A failed switch-on is not tried again before this moment, whatever
    /// else asks for a fresh look in between.
    private var retryNotBefore: Date?
    /// Told whenever the screen starts or stops depending on this app.
    var onDependence: ((Bool) -> Void)?
    /// Told when switching off begins, before the screens are put back.
    var onTeardown: (() -> Void)?
    /// How often switching on has waited for an earlier desktop to close.
    private var closingWaits = 0
    private var heldOffFor = ""
    /// For check runs while nobody is there to unlock the screen: the real
    /// lock is not looked at, only the stand-in signals.
    var ignoreLock = false {
        didSet { if ignoreLock { locked = false } }
    }
    /// For check runs: makes this many switch-ons fail first.
    var injectedFailures = 0
    /// Above zero while a switch on or off is under way. Those steps pump
    /// events, so menu commands and timers can arrive in the middle of one.
    private var busy = 0
    private var idleWork: [() -> Void] = []
    private var needsRestart = false
    private var generation = 0
    private var captureRestarts: [Date] = []
    private var layoutRestarts: [Date] = []
    private var lastStreamRestart = Date.distantPast
    private var silentRestarts = 0
    private var expectedMain: CGDirectDisplayID = 0
    private var displaySet: Set<CGDirectDisplayID> = []
    private var gatherToken: GatherToken?
    private var virtual: VirtualDisplay?
    private var window: StreamWindow?
    private var pulse: PulseWindow?
    /// When the quiet stream was last asked for a sign of life.
    private var pokedAt: Date?
    private var capture: Capture?
    private var hud: ConfirmHUD?
    private var pointerTimer: Timer?
    private var sweepTimer: Timer?
    private var promptTimer: Timer?
    private var guests: GuestKeeper?
    private var moveAttempts = MoveAttempts()
    private var moving = false
    private var watchdog: Timer?
    private var reconcileWork: DispatchWorkItem?
    private var builtinID: CGDirectDisplayID = 0

    private static func sessionIsOnConsole() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (session["kCGSSessionOnConsoleKey"] as? Bool) ?? true
    }

    static func screenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    init() {
        locked = Self.screenIsLocked()
        if locked { lockedSince = Date() }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleReconcile(after: 0.8)
        }
        // The lock screen cannot be seen through this app's window, so the Mac
        // goes back to its full screen while locked or asleep.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setLocked(true)
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setLocked(false)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.asleep = true
            self?.reconcile()
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.asleep = false
            self?.scheduleReconcile(after: 1.5)
        }
        // The displays can sleep on their own, with the Mac still awake.
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reconcile()
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleReconcile(after: 1)
        }
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sessionInactive = true
            self?.reconcile()
        }
        workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sessionInactive = false
            self?.scheduleReconcile(after: 0.8)
        }
    }

    var isConfirming: Bool { hud != nil }

    /// True while a switch on or off is under way.
    var isBusy: Bool { busy > 0 }

    /// When the last switch off finished.
    private(set) var lastSwitchOff = Date.distantPast
    /// How often "off" was asked for, to notice a request during a switch.
    private var offRequests = 0

    /// While set, the session stays off whatever else is asked of it. The
    /// crop screen sets this, so nothing switches on underneath it.
    var held = false

    /// What the stream has delivered so far, for the check runs.
    var streamActivity: (buffers: Int, longestGap: TimeInterval) { capture?.activity ?? (0, 0) }

    /// Runs `work` now, or as soon as the switch that is under way has finished.
    func whenIdle(_ work: @escaping () -> Void) {
        if busy == 0 {
            work()
        } else {
            idleWork.append(work)
        }
    }

    private func enterBusy() { busy += 1 }

    private func leaveBusy() {
        busy -= 1
        guard busy == 0, !idleWork.isEmpty else { return }
        let timer = Timer(timeInterval: 0.05, repeats: false) { [weak self] _ in self?.runIdleWork() }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func runIdleWork() {
        guard busy == 0 else { return }
        let work = idleWork
        idleWork = []
        for item in work { item() }
    }

    /// The screen that shows the working desktop, while on.
    var desktopScreen: NSScreen? {
        guard let display = virtual else { return nil }
        return Displays.screen(for: display.id)
    }

    func setLocked(_ value: Bool, standIn: Bool = false) {
        locked = value
        lockedSince = value ? Date() : nil
        lockIsStandIn = value && standIn
        if value {
            reconcile()
        } else {
            scheduleReconcile(after: 0.8)
        }
    }

    // MARK: Intent

    func turnOn() {
        wanted = true
        lastError = nil
        // Asked for by the person: no waiting out an earlier failure, and
        // earlier failures do not count against this try.
        retryNotBefore = nil
        failures.removeAll()
        reconcile()
    }

    func turnOff() {
        offRequests += 1
        wanted = false
        replanUntil = nil
        retryNotBefore = nil
        reconcile()
    }

    /// Applies changed settings. If a switch is under way, this waits its turn.
    func restart() {
        needsRestart = true
        reconcile()
    }

    func shutdown() {
        wanted = false
        reconcileWork?.cancel()
        idleWork = []
        if virtual != nil {
            Log.info("turning off (quit)")
            teardown(wait: false)
        }
    }

    private func scheduleReconcile(after delay: TimeInterval) {
        reconcileWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reconcile() }
        reconcileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reconcile() {
        reconcileWork?.cancel()
        reconcileWork = nil
        guard busy == 0 else {
            scheduleReconcile(after: 0.5)
            return
        }
        let standDown = standDownReason()
        if wanted, let standDown, !standDown.announced {
            // No notice is certain to follow a lock or a display sleep that
            // nobody announced. Look again.
            scheduleReconcile(after: 3)
        }
        let shouldBeOn = wanted && !held && standDown == nil
        // After a lock, a sleep or a closed lid the displays have settled,
        // so the next plan starts from what macOS reports then.
        if standDown != nil { replanUntil = nil }
        if needsRestart, state == .on, shouldBeOn {
            needsRestart = false
            deactivate(reason: "restart")
            // Things may have changed while that ran, so decide afresh.
            scheduleReconcile(after: 0)
            return
        }
        needsRestart = false
        if state == .off, wanted, !shouldBeOn {
            let why = held ? "adjusting" : standDown?.why ?? ""
            if why != heldOffFor {
                heldOffFor = why
                Log.info("waiting to switch on (\(why))")
            }
        } else {
            heldOffFor = ""
        }
        switch (state, shouldBeOn) {
        case (.off, true):
            if let notBefore = retryNotBefore, Date() < notBefore {
                scheduleReconcile(after: notBefore.timeIntervalSinceNow + 0.05)
                return
            }
            retryNotBefore = nil
            // A desktop from a moment ago may still be closing. Planning
            // around it would start from a layout that is about to change.
            if Displays.ownDesktopIsOnline() {
                if closingWaits < 10 {
                    closingWaits += 1
                    if closingWaits == 1 { Log.info("waiting for the earlier working desktop to close") }
                    scheduleReconcile(after: 1)
                    return
                }
                Log.info("the earlier working desktop is still there; going on beside it")
            }
            closingWaits = 0
            do {
                try activate()
            } catch let error as SalvageError {
                fail(error)
            } catch {
                fail(.configurationFailed(error.localizedDescription))
            }
        case (.on, false):
            deactivate(reason: !wanted ? "turned off" : held ? "adjusting" : standDown?.why ?? "")
        case (.on, true):
            checkHealth()
        case (.off, false):
            break
        }
        onChange?()
    }

    /// Why the working area cannot be shown right now, whatever the person
    /// wants. `announced` is false when the app found out by asking, so no
    /// notice can be counted on to say when it is over.
    private func standDownReason() -> (why: String, announced: Bool)? {
        // The lock notice can arrive late or not at all, so ask as well.
        if locked {
            // The unlock notice can be missed as well. Once the lock is a few
            // seconds old, the session's own answer decides, and the app
            // keeps asking until it is over.
            if lockIsStandIn { return ("screen locked", true) }
            if let since = lockedSince, Date().timeIntervalSince(since) > 5, !Self.screenIsLocked() {
                Log.info("no unlock notice came, but the screen is unlocked")
                locked = false
                lockedSince = nil
            } else {
                return ("screen locked", false)
            }
        }
        if !ignoreLock, Self.screenIsLocked() { return ("screen locked", false) }
        if asleep { return ("sleeping", true) }
        if Displays.areAsleep() { return ("sleeping", false) }
        if sessionInactive { return ("another user has the screen", true) }
        // A copy started while another user has the screen is told nothing.
        if !Self.sessionIsOnConsole() { return ("another user has the screen", false) }
        if Displays.builtin() == nil { return ("built-in display gone", true) }
        return nil
    }

    // MARK: On

    private func activate() throws {
        enterBusy()
        defer { leaveBusy() }
        if injectedFailures > 0 {
            injectedFailures -= 1
            throw SalvageError.virtualDisplayFailed
        }
        if Displays.siblingAppIsOn() { throw SalvageError.otherAppActive }

        guard CGPreflightScreenCaptureAccess() else { throw SalvageError.needsScreenRecording }
        guard let builtin = Displays.builtin() else { throw SalvageError.noBuiltinDisplay }
        guard let panel = Displays.panelPixelSize(builtin),
              let nativeMode = Displays.nativeHiDPIMode(builtin, panel: panel) else { throw SalvageError.noNativeMode }

        let settings = Settings.shared
        let pixelsPerInch = Displays.pixelsPerInch(builtin, panel: panel)
        let notch = Displays.notchStrip(builtin, panel: panel)
        let margins = SafeArea.clamp(
            settings.margins ?? Settings.defaultMargins(panel: panel, notch: notch, pixelsPerInch: pixelsPerInch),
            panel: panel
        )
        let textSize = settings.textSize ?? .standard
        let safe = SafeArea.rect(panel: panel, margins: margins)
        let points = SafeArea.virtualPointSize(safe: safe, density: textSize.density)
        let millimetres = CGSize(
            width: Double(safe.width) / pixelsPerInch * 25.4,
            height: Double(safe.height) / pixelsPerInch * 25.4
        )
        let widthInches = Double(safe.width) / pixelsPerInch
        let heightInches = Double(safe.height) / pixelsPerInch

        // Read the arrangement before the new display disturbs it.
        let mainBefore = CGMainDisplayID()
        // A working desktop left over from before must never count as the
        // person's own main display.
        let leftover = Displays.ownDesktopIsOnline()
        var baseline = Baseline(
            builtin: CGDisplayBounds(builtin),
            others: Displays.online()
                .filter { $0 != builtin && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
                .map { DisplayBox(id: $0, frame: CGDisplayBounds($0)) },
            // If an external monitor holds the menu bar, it keeps it.
            mainOther: mainBefore != builtin && !Displays.isOwnDesktop(mainBefore) ? mainBefore : nil
        )
        if replanning || leftover, let home {
            // Right after a monitor came or went, macOS is still rearranging.
            baseline = Baseline.afterChange(current: baseline, home: home)
            Log.info("planning from the remembered arrangement")
        } else {
            home = baseline
        }
        let builtinOld = baseline.builtin
        let mainOther = baseline.mainOther
        let others = baseline.others
        if logCensus { Log.info("windows before: \(Displays.windowCensus())") }
        Log.info("turning on: safe \(safe.width)x\(safe.height)px at (\(safe.x),\(safe.y)), desktop \(points.width)x\(points.height)pt")

        // Only the session holds the display, so letting go of it removes it at once.
        virtual = VirtualDisplay(points: points, millimetres: millimetres)
        // From here until teardown the person sees the Mac only through this
        // app, so a hang must not go unnoticed, switching on included.
        if virtual != nil { onDependence?(true) }
        guard let virtualID = virtual?.id else { throw SalvageError.virtualDisplayFailed }
        let ready = spin(timeout: 5, until: {
            CGDisplayIsOnline(virtualID) != 0 && VirtualDisplay.hiDPIMode(of: virtualID, points: points) != nil
        })
        guard ready, let virtualMode = VirtualDisplay.hiDPIMode(of: virtualID, points: points) else {
            Log.info("virtual display #\(virtualID) not ready: online=\(CGDisplayIsOnline(virtualID)) modes=\(Displays.modes(virtualID).count) \(Displays.describe())")
            teardown()
            throw SalvageError.virtualDisplayFailed
        }
        Log.info("virtual display #\(virtualID) online: \(Displays.describe())")
        let plan = Arrangement.plan(
            builtinOld: builtinOld,
            builtinNewSize: CGSize(width: nativeMode.width, height: nativeMode.height),
            others: others,
            virtualSize: CGSize(width: points.width, height: points.height),
            mainOther: mainOther
        )

        let result = configure { config in
            CGConfigureDisplayMirrorOfDisplay(config, builtin, kCGNullDirectDisplay)
            CGConfigureDisplayWithDisplayMode(config, builtin, nativeMode, nil)
            CGConfigureDisplayWithDisplayMode(config, virtualID, virtualMode, nil)
            CGConfigureDisplayOrigin(config, virtualID, Int32(plan.virtualFrame.minX), Int32(plan.virtualFrame.minY))
            CGConfigureDisplayOrigin(config, builtin, Int32(plan.builtinOrigin.x), Int32(plan.builtinOrigin.y))
            for (id, origin) in plan.others {
                CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
            }
        }
        Log.info("layout step returned \(result.rawValue)")
        guard result == .success else {
            teardown()
            throw SalvageError.configurationFailed("error \(result.rawValue)")
        }
        let settled = spin(timeout: 5, until: {
            CGMainDisplayID() == (mainOther ?? virtualID)
                && CGDisplayMirrorsDisplay(builtin) == kCGNullDirectDisplay
                && Displays.screen(for: builtin) != nil
                && Displays.screen(for: virtualID) != nil
        })
        guard settled else {
            Log.info("layout did not settle: \(Displays.describe())")
            teardown()
            throw SalvageError.configurationFailed("the layout did not take effect")
        }
        Log.info("layout: \(Displays.describe())")
        if logCensus { Log.info("windows after: \(Displays.windowCensus())") }

        builtinID = builtin
        layout = ActiveLayout(
            panel: panel,
            margins: margins,
            safe: safe,
            points: points,
            signature: SafeArea.signature(panel: panel, margins: margins, density: textSize.density),
            diagonalInches: (widthInches * widthInches + heightInches * heightInches).squareRoot()
        )
        expectedMain = mainOther ?? virtualID
        replanUntil = nil
        displaySet = Set(Displays.online())
        silentRestarts = 0
        pokedAt = nil
        lastStreamRestart = .distantPast
        generation += 1
        frameCount = 0
        state = .on
        placeWindow()
        startCapture()
        startPointerGuard()

        let current = generation
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 6, repeats: false) { [weak self] _ in
            guard let self, self.generation == current, self.state == .on, self.frameCount == 0 else { return }
            self.fail(.noPicture)
        }
        // Common modes: it must also fire while a menu or a panel is tracking.
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func configure(_ body: (CGDisplayConfigRef?) -> Void) -> CGError {
        var config: CGDisplayConfigRef?
        let began = CGBeginDisplayConfiguration(&config)
        guard began == .success else { return began }
        body(config)
        // "For app only" means macOS undoes all of this by itself when the
        // app exits, however it exits.
        return CGCompleteDisplayConfiguration(config, .forAppOnly)
    }

    private func placeWindow() {
        guard let layout, let screen = Displays.screen(for: builtinID) else { return }
        let scale = CGFloat(layout.panel.width) / screen.frame.width
        let rect = NSRect(
            x: CGFloat(layout.safe.x) / scale,
            y: CGFloat(layout.panel.height - layout.safe.y - layout.safe.height) / scale,
            width: CGFloat(layout.safe.width) / scale,
            height: CGFloat(layout.safe.height) / scale
        )
        if let window {
            window.place(screenFrame: screen.frame, streamRect: rect)
        } else {
            let created = StreamWindow(screenFrame: screen.frame, streamRect: rect)
            created.orderFrontRegardless()
            window = created
        }
    }

    private func startCapture() {
        guard let display = virtual else { return }
        let current = generation
        let capture = Capture()
        capture.onFrame = { [weak self] surface in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.window?.show(surface)
                self.frameCount += 1
                if self.frameCount == 1 { self.firstFrameArrived() }
            }
        }
        capture.onStopped = { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.generation == current, self.state == .on else { return }
                self.captureStopped(error)
            }
        }
        self.capture = capture
        let id = display.id
        let width = display.points.width * 2
        let height = display.points.height * 2
        Task { [weak self] in
            do {
                try await capture.start(displayID: id, pixelWidth: width, pixelHeight: height)
            } catch {
                let detail = error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self, self.generation == current, self.state == .on else { return }
                    self.fail(.captureFailed(detail))
                }
            }
        }
    }

    /// Whether the person has said they can see the layout that is on. It is
    /// false from the start of a new layout, before the question is even asked.
    private var layoutIsConfirmed: Bool {
        guard let layout else { return false }
        return skipConfirm || Settings.shared.confirmedSignature == layout.signature
    }

    private func firstFrameArrived() {
        Log.info("first frame on screen")
        watchdog?.invalidate()
        movePointerOntoDesktop()
        startSweep()
        guard let layout else { return }
        if layoutIsConfirmed {
            onChange?()
            if !skipConfirm { onSettled?() }
            return
        }
        guard let display = virtual, let screen = Displays.screen(for: display.id) else { return }
        hud = ConfirmHUD(
            screen: screen,
            seconds: confirmSeconds,
            onKeep: { [weak self] in
                guard let self else { return }
                Settings.shared.confirmedSignature = self.layout?.signature
                self.hud = nil
                Log.info("layout confirmed")
                self.onChange?()
                self.sweep()
                self.onSettled?()
            },
            onRevert: { [weak self] in
                guard let self else { return }
                Log.info("layout not confirmed; going back to the full screen")
                Settings.shared.returnToConfirmed()
                self.hud = nil
                self.turnOff()
            },
            onAdjust: { [weak self] in
                guard let self else { return }
                self.hud = nil
                self.turnOff()
                self.onAdjustRequested?()
            }
        )
    }

    /// For checks: what follows a press on "stop sharing" in the menu bar.
    func standInForSystemStop() {
        guard state == .on else { return }
        captureStopped(NSError(domain: SCStreamErrorDomain, code: SCStreamError.userStopped.rawValue))
    }

    private func captureStopped(_ error: Error?) {
        let code = (error as NSError?)?.code ?? 0
        Log.info("stream stopped: \(error?.localizedDescription ?? "no error") (\(code))")
        if code == SCStreamError.userStopped.rawValue {
            // The person pressed "stop sharing" in the menu bar.
            let confirmed = layoutIsConfirmed
            let requests = offRequests + 1
            turnOff()
            // Switching off takes a moment. If the person asked for "off" in
            // that time, it stays off and there is nothing to ask them.
            guard offRequests == requests else {
                Log.info("staying off: that was asked for during the stop")
                return
            }
            onStoppedFromSystemMenu?(confirmed)
            return
        }
        if standDownReason() != nil {
            // A sleeping or locked screen has nothing to capture. No fault.
            reconcile()
            return
        }
        let now = Date()
        captureRestarts = captureRestarts.filter { now.timeIntervalSince($0) < 60 }
        guard captureRestarts.count < 3 else {
            fail(.captureFailed(error?.localizedDescription ?? "stopped"))
            return
        }
        captureRestarts.append(now)
        capture = nil
        startCapture()
    }

    /// macOS may rearrange the displays behind this app's back, for example
    /// when a monitor is plugged in. The layout is then planned afresh.
    private func checkHealth() {
        guard let display = virtual else { return }
        var problem: String?
        if CGDisplayIsOnline(display.id) == 0 {
            problem = "the working desktop disappeared"
        } else if Set(Displays.online()) != displaySet {
            problem = "a display was added or removed"
        } else if CGMainDisplayID() != expectedMain {
            problem = "the main display changed"
        } else if CGDisplayMirrorsDisplay(builtinID) != kCGNullDirectDisplay || CGDisplayIsInMirrorSet(display.id) != 0 {
            problem = "mirroring was switched on"
        } else if Displays.screen(for: builtinID) == nil {
            problem = "the panel has no screen"
        }
        if let problem {
            let now = Date()
            layoutRestarts = layoutRestarts.filter { now.timeIntervalSince($0) < 60 }
            guard layoutRestarts.count < 3 else {
                fail(.configurationFailed("the displays kept changing"))
                return
            }
            layoutRestarts.append(now)
            Log.info("\(problem); starting again")
            replanUntil = Date().addingTimeInterval(40)
            deactivate(reason: "display change")
            scheduleReconcile(after: 0.5)
            return
        }
        placeWindow()
        window?.orderFrontRegardless()
        if let guests, !guests.isFor(panel: CGDisplayBounds(builtinID), desktop: virtualBounds()) { startGuests() }
    }

    // MARK: Pointer

    private func virtualBounds() -> CGRect {
        guard let display = virtual else { return .zero }
        return CGDisplayBounds(display.id)
    }

    private func startPointerGuard() {
        pointerTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.keepPointerOffPanel()
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    /// The panel now only shows a picture, so a pointer that strays onto it
    /// would be lost. Send it back to the nearest spot on the working desktop.
    private func keepPointerOffPanel() {
        guard state == .on, virtual != nil, let location = CGEvent(source: nil)?.location else { return }
        let target: CGPoint
        if let guests {
            guard let next = guests.pointerTarget(from: location) else { return }
            target = next
        } else {
            guard CGDisplayBounds(builtinID).contains(location) else { return }
            target = Arrangement.nearestPoint(to: location, in: virtualBounds(), inset: 4)
        }
        CGWarpMouseCursorPosition(target)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func movePointerOntoDesktop() {
        guard let location = CGEvent(source: nil)?.location else { return }
        let bounds = virtualBounds()
        let elsewhere = Displays.online().contains { $0 != builtinID && CGDisplayBounds($0).contains(location) }
        if !elsewhere || CGDisplayBounds(builtinID).contains(location) {
            CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    // MARK: Windows

    private func startSweep() {
        sweepTimer?.invalidate()
        moveAttempts = MoveAttempts()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        sweepTimer = timer
        // A password box on the panel hides the pointer, so it is looked for
        // more often than ordinary windows.
        promptTimer?.invalidate()
        startGuests()
        let prompts = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.guests?.scan()
            self?.sweep(promptsOnly: true)
        }
        RunLoop.main.add(prompts, forMode: .common)
        promptTimer = prompts
        sweep()
    }

    /// Windows that hide from screen capture are missing from the picture.
    /// The keeper puts the real ones on the panel, and the picture makes way.
    private func startGuests() {
        guests?.stop()
        guests = nil
        window?.open([])
        guard let layout, let display = virtual else { return }
        let panel = CGDisplayBounds(builtinID)
        let desktop = virtualBounds()
        let map = GuestMap(
            desktop: desktop,
            area: GuestMap.area(panelBounds: panel, panel: layout.panel, safe: layout.safe)
        )
        let id = display.id, builtin = builtinID
        let keeper = GuestKeeper(panel: panel, map: map) {
            // Clear of the menu bar and the Dock in the picture, and of the
            // panel's own menu bar, above which macOS lets no window go.
            var room = map.area
            if let screen = Displays.screen(for: id) {
                let usable = screen.visibleFrame, full = screen.frame
                room = map.toPanel(CGRect(
                    x: desktop.minX + usable.minX - full.minX,
                    y: desktop.minY + full.maxY - usable.maxY,
                    width: usable.width,
                    height: usable.height
                ))
            }
            if let screen = Displays.screen(for: builtin) {
                let top = panel.minY + screen.frame.maxY - screen.visibleFrame.maxY
                if top > room.minY { room = CGRect(x: room.minX, y: top, width: room.width, height: max(room.maxY - top, 1)) }
            }
            return room
        }
        keeper.onHoles = { [weak self] holes in
            // From the top left of all displays to the bottom left of the panel.
            self?.window?.open(holes.map {
                NSRect(x: $0.minX - panel.minX, y: panel.maxY - $0.maxY, width: $0.width, height: $0.height)
            })
        }
        keeper.onRefused = { [weak self] name in self?.onHiddenWindow?(name) }
        guests = keeper
        keeper.scan()
    }

    private func tick() {
        guard state == .on else { return }
        // The displays may have gone to sleep without a word.
        if Displays.areAsleep() {
            reconcile()
            return
        }
        // If anything took the picture off the screen, put it back.
        if let window, !window.isVisible { window.orderFrontRegardless() }
        checkStream()
        sweep()
    }

    /// A stream can stall without reporting an error. ScreenCaptureKit calls
    /// back many times a second even when nothing on the desktop moves, so
    /// five silent seconds mean trouble. Start a fresh stream; if two fresh
    /// ones in a row stay silent too, go back to the full screen.
    private func checkStream() {
        guard frameCount > 0, let capture else { return }
        // A sleeping display sends nothing, and that is no fault.
        if CGDisplayIsAsleep(builtinID) != 0 { return }
        let now = Date()
        switch StreamWatch.step(
            silence: capture.silence,
            sincePoke: pokedAt.map { now.timeIntervalSince($0) },
            sinceRestart: now.timeIntervalSince(lastStreamRestart),
            restarts: silentRestarts
        ) {
        case .fine:
            if capture.activity.buffers > 0 {
                silentRestarts = 0
                pokedAt = nil
            }
            return
        case .wait:
            return
        case .poke:
            // On a still screen silence is normal, so ask for a sign of life
            // first: redraw one point of the working desktop.
            poke()
            pokedAt = now
            return
        case .giveUp:
            pokedAt = nil
            fail(.noPicture)
            return
        case .restart:
            pokedAt = nil
        }
        silentRestarts += 1
        lastStreamRestart = Date()
        Log.info(String(format: "nothing from the stream for %.0f s; starting a fresh one", capture.silence))
        capture.stop()
        self.capture = nil
        startCapture()
    }

    private func poke() {
        guard let screen = desktopScreen else { return }
        if pulse == nil { pulse = PulseWindow(on: screen.frame) }
        pulse?.setFrameOrigin(screen.frame.origin)
        pulse?.orderFrontRegardless()
        pulse?.beat()
    }


    /// macOS keeps a window with the display it is on, so windows that were
    /// open on the full screen end up on the hidden panel. This moves them
    /// onto the working desktop, and catches any that open there later.
    private func sweep(promptsOnly: Bool = false) {
        guard state == .on, virtual != nil, !moving else { return }
        let panel = CGDisplayBounds(builtinID)
        let strays = WindowGatherer.strays(on: panel)
        let trusted = WindowGatherer.isTrusted
        guard !strays.isEmpty, trusted else {
            moveAttempts = MoveAttempts()
            // Hidden windows cannot be brought into view without it either.
            let unseen = trusted ? 0 : guests?.waiting ?? 0
            onStrays?(strays.count + unseen)
            return
        }
        onStrays?(0)
        let pids = moveAttempts.toTry(strays, promptsOnly: promptsOnly)
        guard !pids.isEmpty else { return }
        moving = true
        let token = GatherToken()
        gatherToken = token
        WindowGatherer.gather(pids: pids, from: panel, into: virtualBounds(), sparing: guests?.framesByApp ?? [:], token: token) { [weak self] moved in
            if moved > 0 { Log.info("moved \(moved) window(s) onto the working desktop") }
            guard let self, self.gatherToken === token else { return }
            self.gatherToken = nil
            self.moving = false
        }
    }

    /// The menu command: try again, including apps that refused before.
    func bringWindowsIntoView() {
        moveAttempts = MoveAttempts()
        guests?.retry()
        sweep()
    }

    // MARK: Off

    /// A failed switch-on is tried again twice, a little later each time. At
    /// login in particular, macOS may not be ready on the first attempt.
    private func fail(_ error: SalvageError) {
        Log.info("failed: \(error.message)")
        teardown()
        if wanted, let standDown = standDownReason() {
            // Nothing can be shown on a sleeping or locked screen, so a
            // failure there says nothing about the setup. Wait it out.
            Log.info("not counted: \(standDown.why)")
            scheduleReconcile(after: 3)
            onChange?()
            return
        }
        let now = Date()
        failures = failures.filter { now.timeIntervalSince($0) < RetryPolicy.window }
        failures.append(now)
        if wanted, error.isWorthRetrying, let delay = RetryPolicy.delay(afterFailures: failures.count) {
            Log.info(String(format: "trying again in %.0f s", delay))
            retryNotBefore = now.addingTimeInterval(delay)
            scheduleReconcile(after: delay)
            onChange?()
            return
        }
        lastError = error.message
        wanted = false
        replanUntil = nil
        retryNotBefore = nil
        onChange?()
        onFailure?(error)
    }

    private func deactivate(reason: String) {
        Log.info("turning off (\(reason))")
        teardown()
        onChange?()
    }

    private func teardown(wait: Bool = true) {
        enterBusy()
        defer { leaveBusy() }
        generation += 1
        // Off from this moment, so nothing that runs during the wait below
        // takes the session for a working one.
        state = .off
        layout = nil
        onTeardown?()
        // A window move still in flight must not touch the restored layout.
        gatherToken?.cancel()
        gatherToken = nil
        watchdog?.invalidate()
        watchdog = nil
        pointerTimer?.invalidate()
        pointerTimer = nil
        sweepTimer?.invalidate()
        sweepTimer = nil
        promptTimer?.invalidate()
        promptTimer = nil
        guests?.stop()
        guests = nil
        moving = false
        hud?.close()
        hud = nil
        capture?.stop()
        capture = nil
        window?.orderOut(nil)
        window = nil
        pulse?.orderOut(nil)
        pulse = nil
        pokedAt = nil
        let hadDisplay = virtual != nil
        let removedID = virtual?.id ?? 0
        virtual = nil
        if hadDisplay {
            CGRestorePermanentDisplayConfiguration()
            if wait {
                // Until the virtual display is gone from both CoreGraphics and AppKit.
                spin(timeout: 3, until: {
                    !Displays.online().contains(removedID) && Displays.screen(for: removedID) == nil
                })
                spin(timeout: 0.2)
            }
            Log.info("restored: \(Displays.describe())")
            if logCensus { Log.info("windows restored: \(Displays.windowCensus())") }
            lastSwitchOff = Date()
        }
        // Only now: a hang while the full screen is coming back must still
        // end the process, so that macOS finishes the job.
        onDependence?(false)
        onStrays?(0)
    }
}

/// Tells a window move that is running in the background to stop.
final class GatherToken {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

/// Moves other apps' windows with the Accessibility API. It only runs once
/// the person has allowed it in System Settings.
enum WindowGatherer {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the macOS prompt that leads to the Accessibility list.
    static func requestTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    /// Windows of other apps whose centre sits on the panel: ordinary ones,
    /// and the boxes in which macOS asks for a password or an answer.
    /// Reading window positions needs no permission.
    static func strays(on panel: CGRect) -> [Stray] {
        guard !panel.isEmpty else { return [] }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        let own = getpid()
        return list.compactMap { info in
            guard let level = info[kCGWindowLayer as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width > 80, bounds.height > 80,
                  panel.contains(CGPoint(x: bounds.midX, y: bounds.midY)) else { return nil }
            let owner = level == 0 ? nil : NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            guard StrayRule.belongsOnDesktop(level: level, owner: owner) else { return nil }
            // A window that hides from screen capture is on the panel to be seen.
            let sharing = info[kCGWindowSharingState as String] as? Int ?? 1
            guard !GuestRule.isGuest(sharing: sharing, level: level, owner: owner) else { return nil }
            return Stray(pid: pid, isPrompt: StrayRule.isPrompt(level: level, owner: owner))
        }
    }

    /// Moves these apps' windows from the panel onto the desktop, then reports
    /// on the main queue how many it moved.
    static func gather(pids: Set<pid_t>, from panel: CGRect, into desktop: CGRect, sparing guests: [pid_t: [CGRect]] = [:], token: GatherToken, completion: ((Int) -> Void)? = nil) {
        guard isTrusted, !panel.isEmpty, !desktop.isEmpty else {
            completion?(0)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var moved = 0
            for pid in pids {
                if token.isCancelled { break }
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.5)
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                      let windows = value as? [AXUIElement] else { continue }
                for window in windows {
                    guard let frame = frame(of: window),
                          !(guests[pid] ?? []).contains(where: { same($0, frame) }),
                          panel.contains(CGPoint(x: frame.midX, y: frame.midY)),
                          !flag(window, kAXMinimizedAttribute as String),
                          !flag(window, "AXFullScreen") else { continue }
                    let target = WindowPlacement.moved(frame, from: panel, into: desktop)
                    // The layout this was planned for may be gone by now.
                    if token.isCancelled { break }
                    if set(target, of: window) { moved += 1 }
                }
            }
            DispatchQueue.main.async { completion?(moved) }
        }
    }

    /// Whether two readings are of the same window.
    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    /// Places a window. True when its app accepted the position.
    static func set(_ target: CGRect, of window: AXUIElement) -> Bool {
        var size = target.size
        var origin = target.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let originValue = AXValueCreate(.cgPoint, &origin) else { return false }
        // Size, place, then size again: some apps limit a window's size to
        // the display it is on at that moment.
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        let placed = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        return placed == .success
    }

    private static func flag(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionRef = positionValue, let sizeRef = sizeValue,
              CFGetTypeID(positionRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }
}
