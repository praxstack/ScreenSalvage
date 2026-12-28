/// Decides where the empty menu bar item goes and how wide it is, from
/// readings of where macOS put it. It draws nothing and knows no clock, so
/// the whole search can be tested against a made-up menu bar.
///
/// macOS orders menu bar items by a "preferred position", a number that
/// grows from right to left. It is not a distance: other apps' numbers can be
/// far from where their icons really are. So the only safe way to a place is
/// to try a number, look, and halve the range between good and bad.
public struct CameraPlacement: Equatable {
    public enum Action: Equatable {
        /// Nothing to do.
        case none
        /// Look again soon: the menu bar may still be moving.
        case readAgain
        /// Put the item at this preferred position, this wide.
        case place(preferred: Double, width: Double)
        /// Leave it where it is and make it this wide.
        case resize(width: Double)
    }

    public enum Outcome: Equatable {
        case searching
        case clear
        /// Even at the far right, icons to the item's right reach under the camera.
        case tooManyIcons
    }

    /// macOS reads 0 as "no position" and puts the item at the far left.
    public static let nearest = 1.0
    /// Icons may reach this far past the edge before anything moves. It is
    /// the cushion `CameraGap.span` leaves on each side of the housing.
    public static let tolerance = 4.0
    /// Room to spare that is worth trying to fit another icon into.
    static let worthAnIcon = 36.0
    static let searchLimit = 12
    /// Quick looks, about 0.05 s apart, before a reading is acted on whatever
    /// it says, and how many of them may still show the place before a move.
    static let waitLimit = 20
    static let unmovedLimit = 10
    /// Every bad try puts an icon under the camera for a second. So once a
    /// good place is known, this many more bad tries end the search.
    static let badTriesAllowed = 2
    /// Room that may stay unused right of the camera after a rescue, and that
    /// does not start a search when the last place still works. An icon that
    /// comes and goes, such as a timer, takes about this much.
    static let fairShare = 120.0
    /// Two of the smallest icons with the space macOS puts between them.
    static let twoIcons = 72.0

    public let span: ClosedRange<Double>
    public let desktopWidth: Double
    public private(set) var preferred: Double
    public private(set) var width: Double
    public private(set) var outcome = Outcome.searching
    /// The spare room right of the camera when the last search ended. The
    /// same room again means the same icons, so the search is not repeated
    /// at every switch-on.
    public private(set) var settledSpare: Double?

    private struct Good: Equatable {
        var preferred: Double
        var gap: Double?
    }

    private var lastGap: Double?
    private var waits = 0
    private var gapNow: Double?
    private var gapBeforeMove: Double?
    private var unmovedReads = 0
    /// Looks in a row, about one a second, with much room unused, and how
    /// many it takes to search again. It doubles each time.
    private var roomyLooks = 0
    private var roomyLimit = 30
    private var searching = false
    private var triedFurtherLeft = false
    private var rescuing = false
    private var probes = 0
    private var badTries = 0
    /// The spare room, beyond the reserve, with which a search is content.
    private var content = worthAnIcon
    /// The smallest number known to give the best place so far.
    private var low = Good(preferred: nearest, gap: nil)
    /// The largest number known to be good. It can be beyond `low` when two
    /// numbers gave the same place.
    private var reach = nearest
    private var high: Double?
    private var highGap: Double?
    private var stride = 1.0
    /// Extra room a new place must have, so that a clock gaining a digit does
    /// not push icons under the camera. It grows when it proves too small.
    private var reserve = 6.0

    public init(span: ClosedRange<Double>, desktopWidth: Double, savedPreferred: Double?, settledSpare: Double?) {
        self.span = span
        self.desktopWidth = desktopWidth
        self.settledSpare = settledSpare
        // The first time, start a little inside the room to the right of the camera.
        let first = savedPreferred ?? (desktopWidth - span.upperBound - 60)
        preferred = max(Self.nearest, first)
        content = savedPreferred == nil ? Self.worthAnIcon : Self.fairShare
        // Never narrower than the camera, so that icons on its left are not
        // under the camera while the right place is being looked for.
        width = span.upperBound - span.lowerBound + Self.worthAnIcon
    }

    private var room: Double { desktopWidth - span.upperBound }

    /// Whether an item found here needs a look now: icons on its right have
    /// pushed it past the camera, or its left end no longer meets the camera.
    /// Never during a search, which has its own looks.
    public func isOff(rightGap: Double) -> Bool {
        guard !searching else { return false }
        let pushed = rightGap - room > Self.tolerance && preferred > Self.nearest
        return pushed || abs(needed(rightGap) - width) > Self.tolerance / 2
    }

    /// Takes a reading: how far the item's right edge is from the right edge
    /// of the screen. Icons are packed from the right, so that distance is
    /// the same on every screen.
    /// `scheduled` is false for looks asked for by a push, which can come many
    /// times a second and so must not count as time passing.
    public mutating func read(rightGap: Double, scheduled: Bool = true) -> Action {
        // Act only on two readings that agree. An icon that never holds still
        // must not stop everything, so after a while the worse of the last
        // two readings counts.
        guard let last = lastGap else {
            lastGap = rightGap
            return .readAgain
        }
        lastGap = rightGap
        var gap = rightGap
        if abs(last - rightGap) > 1 {
            if waits < Self.waitLimit {
                waits += 1
                return .readAgain
            }
            gap = max(last, rightGap)
        }
        // The same gap as before the move: either the same slot, or macOS has
        // not moved the item yet. Look a few more times before believing it.
        if let old = gapBeforeMove, abs(old - gap) <= 1, unmovedReads < Self.unmovedLimit, waits < Self.waitLimit {
            unmovedReads += 1
            waits += 1
            return .readAgain
        }
        waits = 0
        gapBeforeMove = nil
        gapNow = gap
        return searching ? judge(gap) : watch(gap, scheduled: scheduled)
    }

    private mutating func watch(_ gap: Double, scheduled: Bool) -> Action {
        let overshoot = gap - room
        if overshoot > Self.tolerance {
            guard preferred > Self.nearest else {
                outcome = .tooManyIcons
                return fit(gap)
            }
            // Icons reach under the camera. This place is bad; the far right
            // is the best there is, so the answer lies between the two.
            // It was clear before, so the icons have outgrown their room.
            if outcome == .clear {
                content = Self.fairShare
                reserve = min(reserve + overshoot, 48)
            }
            begin(low: Good(preferred: Self.nearest, gap: nil), high: preferred)
            highGap = gap
            let guess = preferred - overshoot - 12
            return go(to: guess > Self.nearest ? guess : (Self.nearest + preferred) / 2)
        }
        outcome = .clear
        let spare = room - gap
        if !triedFurtherLeft {
            triedFurtherLeft = true
            if spare > reserve + content, settledSpare.map({ abs($0 - spare) > 30 }) ?? true {
                begin(low: Good(preferred: preferred, gap: gap), high: nil)
                return next(spare: spare)
            }
        }
        // Something that took room for a while (a very long row of menus, an
        // icon that has gone) can leave the item too far right. Come back.
        if spare > reserve + Self.fairShare, settledSpare.map({ abs($0 - spare) > 30 }) ?? true {
            if scheduled { roomyLooks += 1 }
            if roomyLooks >= roomyLimit {
                roomyLimit = min(roomyLimit * 2, 3600)
                content = Self.fairShare
                begin(low: Good(preferred: preferred, gap: gap), high: nil)
                return next(spare: spare)
            }
        } else {
            roomyLooks = 0
        }
        return fit(gap)
    }

    private mutating func begin(low: Good, high: Double?) {
        searching = true
        roomyLooks = 0
        triedFurtherLeft = true
        probes = 0
        badTries = 0
        stride = 1
        self.low = low
        self.high = high
        rescuing = high != nil && outcome == .clear
        highGap = nil
        reach = low.preferred
        outcome = .searching
    }

    private mutating func judge(_ gap: Double) -> Action {
        let spare = room - gap
        // After a push, the first place that is clear on both sides, or will
        // be without a great stretch, will do: the icon has already grown, and
        // trying on would only put icons under the camera again.
        let covers = desktopWidth - gap - width <= span.lowerBound + Self.tolerance
        if rescuing, spare >= 0, covers || spare <= reserve + content {
            low = Good(preferred: preferred, gap: gap)
            return finish()
        }
        guard spare >= reserve else {
            high = preferred
            highGap = gap
            if low.gap != nil { badTries += 1 }
            return badTries >= Self.badTriesAllowed ? finish() : next(spare: 0)
        }
        reach = preferred
        if let known = low.gap, abs(known - gap) <= 1 {
            // Another number for the same place: keep the smaller one, or the
            // saved number would creep up at every search.
            stride *= 2
        } else {
            low = Good(preferred: preferred, gap: gap)
            stride = 1
        }
        if spare <= reserve + content { return finish() }
        return next(spare: spare)
    }

    /// Halfway to the nearest known bad place, or a step into the spare room
    /// when none is known yet.
    private mutating func next(spare: Double) -> Action {
        if probes >= Self.searchLimit || (high.map { $0 - reach < 2 } ?? false) { return finish() }
        // Only one icon lies between the good place and the bad one.
        if let bad = highGap, let good = low.gap, bad - good < Self.twoIcons { return finish() }
        return go(to: high.map { (reach + $0) / 2 } ?? reach + max(24, spare) * stride)
    }

    private mutating func go(to place: Double) -> Action {
        probes += 1
        // Not wider while trying: macOS hides an item it has no room for.
        return move(to: place, width: width)
    }

    /// Ends on the best place found, which is the far right if none was good.
    private mutating func finish() -> Action {
        searching = false
        // A rescue may have judged places while something took room for a
        // moment, so only a search to the left counts as the last word.
        settledSpare = rescuing ? nil : low.gap.map { room - $0 }
        if preferred == low.preferred { return low.gap.map { fit($0) } ?? .readAgain }
        return move(to: low.preferred, width: low.gap.map(needed) ?? width)
    }

    private mutating func move(to place: Double, width: Double) -> Action {
        preferred = place
        self.width = width
        lastGap = nil
        waits = 0
        gapBeforeMove = gapNow
        unmovedReads = 0
        return .place(preferred: place, width: width)
    }

    /// The width that brings the item's left edge to the camera's left edge.
    private func needed(_ gap: Double) -> Double {
        max(1, desktopWidth - gap - span.lowerBound)
    }

    private mutating func fit(_ gap: Double) -> Action {
        let width = needed(gap)
        if outcome == .searching { outcome = .clear }
        // Half the cushion: small changes are not worth moving every icon for.
        guard abs(width - self.width) > Self.tolerance / 2 else { return .none }
        self.width = width
        return .resize(width: width)
    }
}
