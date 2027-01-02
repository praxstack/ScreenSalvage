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

    /// Where a window goes so that it covers none of `boxes`: into the free
    /// part of `room` that lets it keep most of its size, then the nearest.
    public static func aside(_ frame: CGRect, from boxes: [CGRect], in room: CGRect, gap: CGFloat = 12) -> CGRect {
        guard boxes.contains(where: { $0.intersects(frame) }) else { return fitted(frame, in: room) }
        let taken = boxes.map { $0.insetBy(dx: -gap, dy: -gap).intersection(room) }.filter { !$0.isNull }
        // Every free part is bounded by edges of the room or of a box.
        let xs = Set([room.minX, room.maxX] + taken.flatMap { [$0.minX, $0.maxX] }).sorted()
        let ys = Set([room.minY, room.maxY] + taken.flatMap { [$0.minY, $0.maxY] }).sorted()
        var best: (frame: CGRect, size: CGFloat, distance: CGFloat)?
        for (i, left) in xs.enumerated() {
            for right in xs[(i + 1)...] {
                for (j, top) in ys.enumerated() {
                    for bottom in ys[(j + 1)...] {
                        let part = CGRect(x: left, y: top, width: right - left, height: bottom - top)
                        // Rounding may take up to a point off each side.
                        guard part.width >= 2, part.height >= 2,
                              !taken.contains(where: { $0.intersects(part) }) else { continue }
                        let spot = fitted(frame, in: part)
                        let size = spot.width * spot.height
                        let distance = hypot(spot.midX - frame.midX, spot.midY - frame.midY)
                        if let best, size < best.size || (size == best.size && distance >= best.distance) { continue }
                        best = (spot, size, distance)
                    }
                }
            }
        }
        return best?.frame ?? fitted(frame, in: room)
    }

    /// For a window that will not shrink: beside all of `boxes` at its own size,
    /// where most of it stays in `room`. The rest hangs over the edge.
    public static func beside(_ frame: CGRect, _ boxes: [CGRect], in room: CGRect, gap: CGFloat = 12) -> CGRect {
        guard let first = boxes.first else { return frame }
        let box = boxes.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -gap, dy: -gap)
        let inside = fitted(frame, in: room).origin
        let spots = [
            CGPoint(x: box.minX - frame.width, y: inside.y), CGPoint(x: box.maxX, y: inside.y),
            CGPoint(x: inside.x, y: box.maxY), CGPoint(x: inside.x, y: box.minY - frame.height),
        ].map { CGRect(origin: $0, size: frame.size) }
        func seen(_ r: CGRect) -> CGFloat { let part = r.intersection(room); return part.isNull ? 0 : part.width * part.height }
        return spots.max { seen($0) < seen($1) } ?? frame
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
