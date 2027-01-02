import CoreGraphics

/// A "guest" is a window that keeps itself out of screen captures, such as a
/// browser window in which a password is being typed. The picture of the
/// desktop is a capture, so a guest is missing from it. The real window is
/// shown on the panel instead, at the place where its picture would have been.
/// It is never captured: it stays as private as its app wants it.
public enum GuestRule {
    /// kCGWindowSharingState of a window that may not be captured.
    public static let hidden = 0
    /// Ordinary and floating windows.
    public static let levels = 0..<20
    /// From the Dock's level up most things are overlays, menus and the like,
    /// but some apps keep the window one works in up here. Such a window is a
    /// guest only once Accessibility has confirmed that it is a window.
    public static let highLevels = 20..<1500
    /// The level of the picture on the panel. A window above it covers the
    /// picture whether or not there is an opening for it.
    public static let pictureLevel = 1000

    public static func isGuest(sharing: Int, level: Int, owner: String? = nil) -> Bool {
        guard sharing == hidden, !StrayRule.isPrompt(level: level, owner: owner) else { return false }
        if levels.contains(level) { return true }
        // Up here macOS keeps its own things: the Dock, the menu bar, and so on.
        return highLevels.contains(level) && owner?.hasPrefix("com.apple.") != true
    }

    public static func needsConfirming(level: Int) -> Bool { highLevels.contains(level) }
    public static func coversPicture(level: Int) -> Bool { level >= pictureLevel }

    /// A high window over (nearly) a whole display is a veil, such as a dimmer
    /// or a drawing layer. An opening for it would take the picture away.
    public static func isVeil(_ frame: CGRect, level: Int, display: CGRect) -> Bool {
        needsConfirming(level: level) && frame.width >= display.width * 0.9 && frame.height >= display.height * 0.9
    }

    /// How often to ask an app to move its window before leaving it alone.
    public static let tries = 3
}

/// Converts between the working desktop and the part of the panel that shows
/// its picture. Both are in global points with the origin at the top left.
public struct GuestMap: Equatable {
    public let desktop: CGRect
    public let area: CGRect

    public init(desktop: CGRect, area: CGRect) {
        self.desktop = desktop
        self.area = area
    }

    /// The working rectangle of the panel, in global points.
    public static func area(panelBounds: CGRect, panel: PixelSize, safe: PixelRect) -> CGRect {
        guard panel.width > 0, panel.height > 0 else { return .zero }
        let x = panelBounds.width / CGFloat(panel.width), y = panelBounds.height / CGFloat(panel.height)
        return CGRect(
            x: panelBounds.minX + CGFloat(safe.x) * x,
            y: panelBounds.minY + CGFloat(safe.y) * y,
            width: CGFloat(safe.width) * x,
            height: CGFloat(safe.height) * y
        )
    }

    private static func convert(_ p: CGPoint, _ from: CGRect, _ to: CGRect) -> CGPoint {
        guard from.width > 0, from.height > 0 else { return p }
        return CGPoint(
            x: to.minX + (p.x - from.minX) * to.width / from.width,
            y: to.minY + (p.y - from.minY) * to.height / from.height
        )
    }

    public func toPanel(_ point: CGPoint) -> CGPoint { Self.convert(point, desktop, area) }
    public func toDesktop(_ point: CGPoint) -> CGPoint { Self.convert(point, area, desktop) }

    public func toPanel(_ rect: CGRect) -> CGRect {
        let a = toPanel(rect.origin), b = toPanel(CGPoint(x: rect.maxX, y: rect.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Where a window on the desktop goes on the panel: same centre in the
    /// picture, same size in points if that fits into `room`.
    public func placed(_ frame: CGRect, in room: CGRect) -> CGRect {
        let centre = toPanel(CGPoint(x: frame.midX, y: frame.midY))
        return Self.fitted(
            CGRect(x: centre.x - frame.width / 2, y: centre.y - frame.height / 2, width: frame.width, height: frame.height),
            in: room
        )
    }

    /// The same window, moved and if need be shrunk until it is inside `room`.
    public static func fitted(_ frame: CGRect, in room: CGRect) -> CGRect {
        let width = min(frame.width, room.width.rounded(.down)), height = min(frame.height, room.height.rounded(.down))
        return CGRect(
            x: min(max(frame.minX, room.minX.rounded(.up)), (room.maxX - width).rounded(.down)),
            y: min(max(frame.minY, room.minY.rounded(.up)), (room.maxY - height).rounded(.down)),
            width: width,
            height: height
        )
    }

    /// Where a window goes so that it does not cover `box`: into the free part
    /// of `room` beside it that lets it keep most of its size, then the nearest.
    public static func aside(_ frame: CGRect, from box: CGRect, in room: CGRect, gap: CGFloat = 12) -> CGRect {
        let wide = box.insetBy(dx: -gap, dy: -gap).intersection(room)
        guard !wide.isNull, frame.intersects(box) else { return fitted(frame, in: room) }
        let free = [
            CGRect(x: room.minX, y: room.minY, width: wide.minX - room.minX, height: room.height),
            CGRect(x: wide.maxX, y: room.minY, width: room.maxX - wide.maxX, height: room.height),
            CGRect(x: room.minX, y: room.minY, width: room.width, height: wide.minY - room.minY),
            CGRect(x: room.minX, y: wide.maxY, width: room.width, height: room.maxY - wide.maxY),
        ].filter { $0.width >= 1 && $0.height >= 1 }.map { fitted(frame, in: $0) }
        func distance(_ r: CGRect) -> CGFloat { hypot(r.midX - frame.midX, r.midY - frame.midY) }
        return free.max {
            let a = $0.width * $0.height, b = $1.width * $1.height
            return a == b ? distance($0) > distance($1) : a < b
        } ?? fitted(frame, in: room)
    }

    public static func fits(_ frame: CGRect, in room: CGRect, slack: CGFloat = 2) -> Bool {
        room.insetBy(dx: -slack, dy: -slack).contains(frame)
    }
}

/// Carries the pointer between the picture of the desktop and the guests. The
/// two lie at the same place on the panel, so to the eye it just moves on.
public struct GuestPointer {
    /// Whether the pointer was on a guest at the last look.
    public private(set) var isOnGuest = false

    public init() {}

    /// - Parameter holes: the visible parts of the guests, on the panel.
    /// - Returns: where the pointer must jump to, or nil to leave it alone.
    public mutating func step(at point: CGPoint, buttonDown: Bool, panel: CGRect, map: GuestMap, holes: [CGRect]) -> CGPoint? {
        if panel.contains(point) {
            if holes.contains(where: { $0.contains(point) }) {
                isOnGuest = true
                return nil
            }
            // A window being dragged or resized may trail behind the pointer.
            if isOnGuest, buttonDown, !holes.isEmpty {
                return map.area.contains(point) ? nil : Arrangement.nearestPoint(to: point, in: map.area)
            }
            let wasOnGuest = isOnGuest
            isOnGuest = false
            return Arrangement.nearestPoint(to: wasOnGuest ? map.toDesktop(point) : point, in: map.desktop, inset: 4)
        }
        isOnGuest = false
        // A drag that began on the desktop stays there.
        guard !buttonDown, map.desktop.contains(point) else { return nil }
        let shown = map.toPanel(point)
        guard holes.contains(where: { $0.insetBy(dx: 1, dy: 1).contains(shown) }) else { return nil }
        isOnGuest = true
        return shown
    }
}
