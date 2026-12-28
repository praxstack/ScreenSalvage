import CoreGraphics

/// The ordinary arrangement of the displays, as planning starts from it.
public struct Baseline: Equatable {
    public var builtin: CGRect
    public var others: [DisplayBox]
    /// The external display that holds the menu bar, if one does.
    public var mainOther: UInt32?

    public init(builtin: CGRect, others: [DisplayBox], mainOther: UInt32?) {
        self.builtin = builtin
        self.others = others
        self.mainOther = mainOther
    }

    /// The arrangement to plan from when the displays have just changed while
    /// the working area was on.
    ///
    /// At that moment macOS is still rearranging: the panel may sit where the
    /// app parked it, and whichever display happens to be the main one is an
    /// accident. So a display seen before keeps the place it had in `home`
    /// (the arrangement read before the app first changed anything), a new
    /// display keeps its place relative to the panel, and the menu bar stays
    /// where the person had it. macOS can hand a display number to a
    /// different monitor later, so "seen before" means the same number and
    /// the same size.
    public static func afterChange(current: Baseline, home: Baseline) -> Baseline {
        let dx = home.builtin.minX - current.builtin.minX
        let dy = home.builtin.minY - current.builtin.minY
        let others = current.others.map { box -> DisplayBox in
            if let known = home.others.first(where: { $0.id == box.id && $0.frame.size == box.frame.size }) { return known }
            return DisplayBox(id: box.id, frame: box.frame.offsetBy(dx: dx, dy: dy))
        }
        let main = home.mainOther.flatMap { id in others.contains(where: { $0.id == id }) ? id : nil }
        return Baseline(builtin: home.builtin, others: others, mainOther: main)
    }
}

/// A display's place in the global desktop. Coordinates have a top-left origin
/// and y grows downward, as CoreGraphics display bounds do.
public struct DisplayBox: Equatable {
    public let id: UInt32
    public var frame: CGRect

    public init(id: UInt32, frame: CGRect) {
        self.id = id
        self.frame = frame
    }
}

public struct ArrangementPlan: Equatable {
    /// At the origin (the main display) unless an external display is main.
    public var virtualFrame: CGRect
    public var builtinOrigin: CGPoint
    public var others: [UInt32: CGPoint]
}

public enum Arrangement {
    private enum Side { case left, right, above, below }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 0.5 && i.height > 0.5
    }

    private static func side(of other: CGRect, relativeTo base: CGRect) -> Side {
        if other.minX >= base.maxX - 1 { return .right }
        if other.maxX <= base.minX + 1 { return .left }
        if other.maxY <= base.minY + 1 { return .above }
        return .below
    }

    /// Plans where every display goes once the virtual desktop takes the
    /// built-in display's place.
    ///
    /// - The virtual desktop takes over from the panel. If the panel was the
    ///   main display, the virtual desktop becomes the main display.
    /// - Each external display keeps the side of the laptop it was on.
    /// - The built-in panel is parked so it touches the virtual desktop only
    ///   at a corner. The pointer then cannot wander onto it by crossing an edge.
    ///
    /// `mainOther` names the external display that holds the menu bar, when the
    /// built-in panel does not. That display then stays the main one, at the
    /// origin, and the virtual desktop takes the panel's place beside it.
    public static func plan(
        builtinOld: CGRect,
        builtinNewSize: CGSize,
        others: [DisplayBox],
        virtualSize: CGSize,
        mainOther: UInt32? = nil
    ) -> ArrangementPlan {
        let virtual = CGRect(origin: .zero, size: virtualSize)
        // Keep at least this much shared edge so the pointer can still cross.
        let overlapKeep: CGFloat = 80

        var placed: [(id: UInt32, frame: CGRect)] = []
        for box in others {
            let size = box.frame.size
            var origin: CGPoint
            let where_ = side(of: box.frame, relativeTo: builtinOld)
            switch where_ {
            case .right, .left:
                let offset = box.frame.minY - builtinOld.minY
                let y = min(max(offset, -size.height + overlapKeep), virtual.height - overlapKeep)
                origin = CGPoint(x: where_ == .right ? virtual.maxX : -size.width, y: y)
            case .above, .below:
                let offset = box.frame.minX - builtinOld.minX
                let x = min(max(offset, -size.width + overlapKeep), virtual.width - overlapKeep)
                origin = CGPoint(x: x, y: where_ == .below ? virtual.maxY : -size.height)
            }
            var frame = CGRect(origin: origin, size: size)
            // Push outward past any display already placed on the same side.
            var guardCount = 0
            while let hit = placed.first(where: { overlaps($0.frame, frame) }), guardCount < 16 {
                switch where_ {
                case .right: frame.origin.x = hit.frame.maxX
                case .left: frame.origin.x = hit.frame.minX - size.width
                case .below: frame.origin.y = hit.frame.maxY
                case .above: frame.origin.y = hit.frame.minY - size.height
                }
                guardCount += 1
            }
            placed.append((box.id, frame))
        }

        let b = builtinNewSize
        let corners = [
            CGPoint(x: -b.width, y: virtual.maxY),   // below-left
            CGPoint(x: virtual.maxX, y: virtual.maxY), // below-right
            CGPoint(x: -b.width, y: -b.height),      // above-left
            CGPoint(x: virtual.maxX, y: -b.height),  // above-right
        ]
        func isFree(_ origin: CGPoint) -> Bool {
            let frame = CGRect(origin: origin, size: b)
            return !placed.contains { overlaps($0.frame, frame) }
        }
        let builtinOrigin: CGPoint
        if let corner = corners.first(where: isFree) {
            builtinOrigin = corner
        } else {
            // Every corner is taken: park it beyond everything, below and left.
            let all = placed.map(\.frame) + [virtual]
            let minX = all.map(\.minX).min() ?? 0
            let maxY = all.map(\.maxY).max() ?? virtual.maxY
            builtinOrigin = CGPoint(x: minX - b.width, y: maxY)
        }

        // macOS treats the display at the origin as the main one.
        var shift = CGPoint.zero
        if let mainOther, let main = placed.first(where: { $0.id == mainOther }) {
            shift = CGPoint(x: -main.frame.minX, y: -main.frame.minY)
        }
        var origins: [UInt32: CGPoint] = [:]
        for item in placed {
            origins[item.id] = CGPoint(x: item.frame.minX + shift.x, y: item.frame.minY + shift.y)
        }
        return ArrangementPlan(
            virtualFrame: virtual.offsetBy(dx: shift.x, dy: shift.y),
            builtinOrigin: CGPoint(x: builtinOrigin.x + shift.x, y: builtinOrigin.y + shift.y),
            others: origins
        )
    }

    /// The point inside `bounds` nearest to `point`, kept `inset` away from the edges.
    public static func nearestPoint(to point: CGPoint, in bounds: CGRect, inset: CGFloat = 2) -> CGPoint {
        let r = bounds.insetBy(dx: inset, dy: inset)
        return CGPoint(
            x: min(max(point.x, r.minX), r.maxX),
            y: min(max(point.y, r.minY), r.maxY)
        )
    }
}

public enum WindowPlacement {
    /// Where a window left on the panel should sit on the working desktop.
    ///
    /// The window keeps its size when it fits and is shrunk when it does not.
    /// It also keeps its place: a window that sat at the right edge of the
    /// panel sits at the right edge of the desktop.
    public static func moved(_ frame: CGRect, from panel: CGRect, into desktop: CGRect, menuBarHeight: CGFloat = 34) -> CGRect {
        let usable = CGRect(
            x: desktop.minX,
            y: desktop.minY + menuBarHeight,
            width: desktop.width,
            height: max(desktop.height - menuBarHeight, 1)
        )
        let size = CGSize(width: min(frame.width, usable.width), height: min(frame.height, usable.height))
        func share(_ offset: CGFloat, of free: CGFloat) -> CGFloat {
            free > 1 ? min(max(offset / free, 0), 1) : 0
        }
        let acrossShare = share(frame.minX - panel.minX, of: panel.width - frame.width)
        let downShare = share(frame.minY - panel.minY, of: panel.height - frame.height)
        return CGRect(
            x: (usable.minX + acrossShare * (usable.width - size.width)).rounded(),
            y: (usable.minY + downShare * (usable.height - size.height)).rounded(),
            width: size.width,
            height: size.height
        )
    }
}

/// Which windows found on the hidden panel belong on the working desktop.
public enum StrayRule {
    /// The macOS programs that ask the person something: the password box,
    /// Touch ID, and system alerts. Their boxes float above everything, the
    /// picture on the panel included. One that opens on the panel therefore
    /// hides the pointer, which is part of the picture and cannot reach it.
    public static let promptOwners: Set<String> = [
        "com.apple.SecurityAgent",
        "com.apple.LocalAuthentication.UIAgent",
        "com.apple.UserNotificationCenter",
    ]

    /// How often to try one app before leaving its window alone. A prompt gets
    /// more tries: it is looked at more often, and may not be ready at first.
    public static let windowTries = 3
    public static let promptTries = 20

    public static func isPrompt(level: Int, owner: String?) -> Bool {
        guard level != 0, let owner else { return false }
        return promptOwners.contains(owner)
    }

    /// Ordinary windows always, floating ones only when macOS is asking
    /// something. Other floating windows (overlays, menus) stay where they are.
    public static func belongsOnDesktop(level: Int, owner: String?) -> Bool {
        level == 0 || isPrompt(level: level, owner: owner)
    }
}

/// One app can have both an ordinary window and a prompt on the panel.
public struct Stray: Hashable {
    let pid: Int32
    let isPrompt: Bool

    public init(pid: Int32, isPrompt: Bool) {
        self.pid = pid
        self.isPrompt = isPrompt
    }
}

public struct MoveAttempts {
    private var counts: [Stray: Int] = [:]

    public init() {}

    /// Accessibility looks at the whole app once. Count only the kinds of
    /// window we went looking for, even if none is ready to move yet.
    public mutating func toTry(_ strays: [Stray], promptsOnly: Bool) -> Set<Int32> {
        let present = Set(strays)
        counts = counts.filter { present.contains($0.key) }
        var pids = Set<Int32>()
        for stray in present where !promptsOnly || stray.isPrompt {
            let limit = stray.isPrompt ? StrayRule.promptTries : StrayRule.windowTries
            guard counts[stray, default: 0] < limit else { continue }
            counts[stray, default: 0] += 1
            pids.insert(stray.pid)
        }
        return pids
    }
}
