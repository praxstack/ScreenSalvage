import CoreGraphics

/// A "guest" is a window that keeps itself out of screen captures, such as a
/// browser window in which a password is being typed. The picture of the
/// desktop is a capture, so a guest is missing from it. The real window is
/// shown on the panel instead, at the place where its picture would have been.
/// It is never captured: it stays as private as its app wants it.
public enum GuestRule {
    /// kCGWindowSharingState of a window that may not be captured.
    public static let hidden = 0
    /// Windows from the Dock's level up are overlays, menus and the like.
    public static let levels = 0..<20

    public static func isGuest(sharing: Int, level: Int, owner: String? = nil) -> Bool {
        sharing == hidden && levels.contains(level) && !StrayRule.isPrompt(level: level, owner: owner)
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
