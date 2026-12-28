import Cocoa
import SalvageCore

enum Log {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let file: FileHandle? = {
        // Opened for appending, so that two copies running for a moment
        // (a handover, a check run) do not write over each other's lines.
        let path = NSHomeDirectory() + "/Library/Logs/ScreenSalvage.log"
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { return nil }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }()

    static func info(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        let data = Data(line.utf8)
        FileHandle.standardError.write(data)
        file?.write(data)
    }

    /// For the hang watcher, which runs while the main thread may be stuck
    /// inside `info`. It shares no file handle and no lock with it, and it
    /// must never wait: the file is written first, and the terminal only if
    /// it takes the line at once.
    static func emergency(_ message: String) {
        var now = time(nil)
        var parts = tm()
        localtime_r(&now, &parts)
        let line = String(format: "[%02d:%02d:%02d.000] %@\n", parts.tm_hour, parts.tm_min, parts.tm_sec, message)
        let path = NSHomeDirectory() + "/Library/Logs/ScreenSalvage.log"
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        if file >= 0 {
            _ = line.withCString { write(file, $0, strlen($0)) }
            close(file)
        }
        let flags = fcntl(STDERR_FILENO, F_GETFL)
        if flags >= 0, fcntl(STDERR_FILENO, F_SETFL, flags | O_NONBLOCK) == 0 {
            _ = line.withCString { write(STDERR_FILENO, $0, strlen($0)) }
        }
    }
}

/// Waits until `condition` is true or the time runs out, while keeping the app alive.
///
/// Inside a running app this pumps AppKit events, not only the run loop:
/// macOS delivers display changes to an app as events, and until they are
/// handled the display functions keep answering with the old layout.
@discardableResult
func spin(timeout: TimeInterval, until condition: () -> Bool = { false }) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        let slice = Date().addingTimeInterval(0.03)
        if let app = NSApp, app.isRunning {
            if let event = app.nextEvent(matching: .any, until: slice, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
        } else {
            RunLoop.current.run(mode: .default, before: slice)
        }
    }
    return condition()
}

/// How much fits on the working screen. Larger text is also the sharpest,
/// because one point then maps to exactly two panel pixels.
enum TextSize: Int, CaseIterable {
    case larger
    case standard
    case moreRoom

    var density: Double {
        switch self {
        case .larger: return 1.0
        case .standard: return 1.1875
        case .moreRoom: return 4.0 / 3.0
        }
    }

    var title: String {
        switch self {
        case .larger: return "Larger"
        case .standard: return "Standard"
        case .moreRoom: return "More Room"
        }
    }

    static func nearest(to density: Double) -> TextSize {
        allCases.min { abs($0.density - density) < abs($1.density - density) } ?? .standard
    }
}

final class Settings {
    static var shared = Settings(suite: nil)

    private let defaults: UserDefaults
    /// True for a check run, which has a store of its own.
    let isTest: Bool

    init(suite: String?) {
        isTest = suite != nil
        if let suite, let store = UserDefaults(suiteName: suite) {
            store.removePersistentDomain(forName: suite)
            defaults = store
        } else {
            defaults = .standard
        }
    }

    var margins: Margins? {
        get {
            guard let data = defaults.data(forKey: "margins") else { return nil }
            return try? JSONDecoder().decode(Margins.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "margins")
            } else {
                defaults.removeObject(forKey: "margins")
            }
        }
    }

    var textSize: TextSize? {
        get {
            guard defaults.object(forKey: "textSize") != nil else { return nil }
            return TextSize(rawValue: defaults.integer(forKey: "textSize"))
        }
        set {
            if let newValue { defaults.set(newValue.rawValue, forKey: "textSize") } else { defaults.removeObject(forKey: "textSize") }
        }
    }

    /// The layout the person last confirmed they could see in full.
    var confirmedSignature: String? {
        get { defaults.string(forKey: "confirmedSignature") }
        set { defaults.set(newValue, forKey: "confirmedSignature") }
    }

    /// The settings behind the last confirmed layout. An area or text size
    /// that is tried out and not confirmed must not be what the next login
    /// switches on.
    private var confirmedMargins: Margins? {
        get { defaults.data(forKey: "confirmedMargins").flatMap { try? JSONDecoder().decode(Margins.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "confirmedMargins") }
    }

    private var confirmedTextSize: TextSize? {
        get { (defaults.object(forKey: "confirmedTextSize") as? Int).flatMap(TextSize.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: "confirmedTextSize") }
    }

    /// Remembers the layout on screen as one the person can see in full.
    func confirm(_ layout: ActiveLayout) {
        confirmedSignature = layout.signature
        confirmedMargins = layout.margins
        confirmedTextSize = textSize ?? .standard
    }

    /// For check runs.
    func pretendConfirmed(_ margins: Margins) {
        confirmedMargins = margins
        confirmedTextSize = textSize ?? .standard
    }

    /// Goes back to the last confirmed area and text size, if there is one.
    func returnToConfirmed() {
        guard let confirmed = confirmedMargins, let size = confirmedTextSize,
              margins != confirmed || (textSize ?? .standard) != size else { return }
        margins = confirmed
        textSize = size
        Log.info("back to the last confirmed area: left \(confirmed.left) right \(confirmed.right) top \(confirmed.top) bottom \(confirmed.bottom)")
    }

    /// Whether menu bar icons are kept out from behind the camera. On unless
    /// the person switches it off.
    var keepCameraClear: Bool {
        get { defaults.object(forKey: "keepCameraClear") == nil ? true : defaults.bool(forKey: "keepCameraClear") }
        set { defaults.set(newValue, forKey: "keepCameraClear") }
    }

    /// The place in the menu bar where the camera's empty item last worked.
    var cameraSpacerPosition: Double? {
        get { defaults.object(forKey: "cameraSpacerPosition") as? Double }
        set { defaults.set(newValue, forKey: "cameraSpacerPosition") }
    }

    /// See `CameraPlacement.settledSpare`.
    var cameraSpacerSpare: Double? {
        get { defaults.object(forKey: "cameraSpacerSpare") as? Double }
        set { defaults.set(newValue, forKey: "cameraSpacerSpare") }
    }

    /// Set once the Accessibility permission has been offered in the setup panel.
    var offeredAccessibility: Bool {
        get { defaults.bool(forKey: "offeredAccessibility") }
        set { defaults.set(newValue, forKey: "offeredAccessibility") }
    }

    /// Set once start-at-login has been switched on for the person. After
    /// that it is theirs to change.
    var offeredLogin: Bool {
        get { defaults.bool(forKey: "offeredLogin") }
        set { defaults.set(newValue, forKey: "offeredLogin") }
    }

    /// Set when start-at-login has just been switched on, so that the copy
    /// launchd starts can say so once.
    var announceLogin: Bool {
        get { defaults.bool(forKey: "announceLogin") }
        set { defaults.set(newValue, forKey: "announceLogin") }
    }

    /// False from each start until a clean quit: a crash leaves it false.
    var endedCleanly: Bool {
        get { defaults.object(forKey: "endedCleanly") == nil ? true : defaults.bool(forKey: "endedCleanly") }
        set { defaults.set(newValue, forKey: "endedCleanly") }
    }

    /// Recent starts that followed an unclean end. See `CrashLoop`.
    var uncleanStarts: [TimeInterval] {
        get { (defaults.array(forKey: "uncleanStarts") as? [TimeInterval]) ?? [] }
        set { defaults.set(newValue, forKey: "uncleanStarts") }
    }

    /// True while the setup panel is open. macOS may quit and reopen the app
    /// in the middle of setup, and this is how setup resumes afterwards.
    var setupInProgress: Bool {
        get { defaults.bool(forKey: "setupInProgress") }
        set { defaults.set(newValue, forKey: "setupInProgress") }
    }

    /// The first guess for a new crop: the damage this app was built for
    /// (about 1.5 inches on the left, 2.5 inches along the bottom), with the
    /// camera notch strip left out.
    static func defaultMargins(panel: PixelSize, notch: Int, pixelsPerInch: Double) -> Margins {
        SafeArea.clamp(
            Margins(left: Int(1.5 * pixelsPerInch), right: 0, top: notch, bottom: Int(2.5 * pixelsPerInch)),
            panel: panel
        )
    }
}

enum Displays {
    static func online() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    /// True while ScreenSalvage CX, the sibling app, has its own desktop
    /// online. It marks its display with these two numbers.
    static func siblingAppIsOn() -> Bool {
        online().contains { CGDisplayVendorNumber($0) == 0x5353 && CGDisplayModelNumber($0) == 0x4358 }
    }

    /// True for a working desktop made by this app.
    static func isOwnDesktop(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == 0x5353 && CGDisplayModelNumber(id) == 0x4C56
    }

    /// True while a working desktop made by this app is online.
    static func ownDesktopIsOnline() -> Bool {
        online().contains(where: isOwnDesktop)
    }

    /// The displays can sleep while the Mac itself stays awake.
    static func areAsleep() -> Bool {
        guard let panel = builtin() else { return false }
        return CGDisplayIsAsleep(panel) != 0
    }

    static func builtin() -> CGDirectDisplayID? {
        online().first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func modes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
    }

    /// The panel's real pixel grid: its largest mode that maps one point to one pixel.
    static func panelPixelSize(_ id: CGDirectDisplayID) -> PixelSize? {
        let oneToOne = modes(id).filter { $0.pixelWidth == $0.width && $0.pixelHeight == $0.height }
        let nativeFlag: UInt32 = 0x0200_0000 // kDisplayModeNativeFlag
        let native = oneToOne.filter { $0.ioFlags & nativeFlag != 0 }
        let pool = native.isEmpty ? oneToOne : native
        guard let best = pool.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        return PixelSize(width: best.width, height: best.height)
    }

    /// The mode that uses every panel pixel at two pixels per point.
    static func nativeHiDPIMode(_ id: CGDirectDisplayID, panel: PixelSize) -> CGDisplayMode? {
        modes(id).first {
            $0.pixelWidth == panel.width && $0.pixelHeight == panel.height
                && $0.width * 2 == panel.width && $0.height * 2 == panel.height
        }
    }

    /// Height in panel pixels of the strip beside the camera notch, or 0 if there is none.
    static func notchStrip(_ id: CGDirectDisplayID, panel: PixelSize) -> Int {
        let shorter = modes(id)
            .filter { $0.pixelWidth == $0.width && $0.width == panel.width && $0.height < panel.height }
            .map(\.height)
        if let below = shorter.max(), panel.height - below <= 140 { return panel.height - below }
        return 0
    }

    static func pixelsPerInch(_ id: CGDirectDisplayID, panel: PixelSize) -> Double {
        let millimetres = CGDisplayScreenSize(id)
        guard millimetres.width > 1 else { return 224 }
        return Double(panel.width) / Double(millimetres.width) * 25.4
    }

    static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    static func describe() -> String {
        online().map { id in
            let b = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            let kind = CGDisplayIsBuiltin(id) != 0 ? "builtin" : "other"
            let main = CGDisplayIsMain(id) != 0 ? " main" : ""
            let mirror = CGDisplayMirrorsDisplay(id)
            let mirrorText = mirror != kCGNullDirectDisplay ? " mirrors \(mirror)" : ""
            return "#\(id) \(kind)\(main)\(mirrorText) at (\(Int(b.minX)),\(Int(b.minY))) \(Int(b.width))x\(Int(b.height))pt"
                + " backing \(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0)"
        }.joined(separator: " | ")
    }

    /// Counts ordinary app windows on each display, by where their centre sits.
    static func windowCensus() -> String {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        let ids = online()
        var counts: [CGDirectDisplayID: Int] = [:]
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width > 60, bounds.height > 60 else { continue }
            let centre = CGPoint(x: bounds.midX, y: bounds.midY)
            if let home = ids.first(where: { CGDisplayBounds($0).contains(centre) }) {
                counts[home, default: 0] += 1
            } else {
                counts[0, default: 0] += 1
            }
        }
        return counts.sorted { $0.key < $1.key }.map { "#\($0.key): \($0.value)" }.joined(separator: ", ")
    }
}

enum Wallpaper {
    /// The desktop picture for a screen, scaled down for the crop preview.
    static func image(for screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2880,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// The one accent colour: the amber of a camera viewfinder's frame lines.
enum Palette {
    static let frame = NSColor(srgbRed: 1.0, green: 0.74, blue: 0.22, alpha: 1)
    static let ink = NSColor(white: 1, alpha: 0.96)
    static let inkSecondary = NSColor(white: 1, alpha: 0.64)
    static let inkTertiary = NSColor(white: 1, alpha: 0.42)
    static let hairline = NSColor(white: 1, alpha: 0.10)
    static let unused = NSColor(white: 0.035, alpha: 1)
}
