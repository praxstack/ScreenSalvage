import Cocoa
import ServiceManagement

/// Starting at login, and starting again after a crash. Both are done by
/// launchd through a launch agent that lives inside the app bundle.
enum LoginAgent {
    static let label = "local.screensalvage.agent"

    private static var service: SMAppService { SMAppService.agent(plistName: "\(label).plist") }

    static var isEnabled: Bool { service.status == .enabled }
    static var needsApproval: Bool { service.status == .requiresApproval }

    /// True when launchd started this process as the agent. Only that copy is
    /// started again if it dies.
    static var isManaged: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }

    /// Only an installed copy may register. A copy in a build folder would
    /// leave launchd pointing at a path that changes.
    static var isInstalled: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    static func enable() throws {
        try service.register()
        // The plain login item from earlier versions would start a second copy.
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
    }

    static func disable() throws {
        try service.unregister()
    }

    /// Asks launchd to start its copy now. True when launchd accepted.
    @discardableResult
    static func start() -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["kickstart", "gui/\(getuid())/\(label)"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// The command-line way to the menu's Start at Login item, for setting
    /// up a Mac without clicking and for the checks. Returns the exit code.
    static func command(_ action: String) -> Int32 {
        var code: Int32 = 0
        switch action {
        case "on":
            guard isInstalled else {
                print("Move ScreenSalvage to the Applications folder first.")
                return 2
            }
            do {
                try enable()
                // The app says so once, the next time the working area is on.
                Settings.shared.offeredLogin = true
                Settings.shared.announceLogin = true
            } catch {
                print("could not switch start at login on: \(error.localizedDescription)")
                code = 1
            }
        case "off":
            do {
                try disable()
                print("The copy that launchd started stops with this. Open ScreenSalvage again to keep using it.")
            } catch {
                print("could not switch start at login off: \(error.localizedDescription)")
                code = 1
            }
        case "status":
            break
        default:
            print("usage: --login on|off|status")
            return 2
        }
        let state = isEnabled ? "on" : needsApproval ? "waiting for your OK in System Settings, Login Items & Extensions" : "off"
        print("start at login: \(state)")
        return code
    }

    /// Other running copies of this app.
    static func otherInstances() -> [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { $0.processIdentifier != own }
    }
}

/// Watches the main thread from another thread. While the working area is on,
/// the person sees their desktop only through this app, and the stop shortcut
/// runs on the main thread too. If that thread hangs, both are gone. So the
/// watcher ends the process: macOS then puts the full screen back by itself,
/// and launchd starts a fresh copy.
final class HangWatch {
    static let limit: TimeInterval = 15

    private let lock = NSLock()
    private var lastBeat = ProcessInfo.processInfo.systemUptime
    private var armed = false

    func start() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.beat() }
        RunLoop.main.add(timer, forMode: .common)
        let thread = Thread { [weak self] in self?.watch() }
        thread.name = "hang watch"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Armed only while the screen depends on the app.
    func set(armed: Bool) {
        lock.lock()
        if armed != self.armed {
            self.armed = armed
            lastBeat = ProcessInfo.processInfo.systemUptime
        }
        lock.unlock()
    }

    private func beat() {
        lock.lock()
        lastBeat = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    private func watch() {
        while true {
            Thread.sleep(forTimeInterval: 2)
            lock.lock()
            // This clock stands still while the Mac sleeps, as the main thread does.
            let silent = ProcessInfo.processInfo.systemUptime - lastBeat
            let isArmed = armed
            lock.unlock()
            if isArmed, silent > Self.limit {
                Log.emergency("the app stopped responding for \(Int(silent)) s while the screen depended on it; quitting so that macOS puts the full screen back")
                _exit(70)
            }
        }
    }
}
