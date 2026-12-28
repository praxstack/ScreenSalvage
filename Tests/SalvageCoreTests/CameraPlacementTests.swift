import XCTest
@testable import SalvageCore

/// A made-up menu bar that orders icons the way macOS does: by preferred
/// position from the right, with 0 meaning "none", which is the far left.
private struct FakeBar {
    /// The clock and the other system icons, always to the right of apps.
    var system = 200.0
    var icons: [(preferred: Double, width: Double)]

    func gap(at preferred: Double) -> Double {
        system + icons.filter { preferred <= 0 || $0.preferred < preferred }.map(\.width).reduce(0, +)
    }
}

/// The same numbers in every run, so that a failure can be repeated.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class CameraPlacementTests: XCTestCase {
    // The camera of a 15-inch Air on a 1836 pt desktop: 851 pt are free to its right.
    private let span = 769.0...985.0
    private let desktop = 1836.0
    private var room: Double { desktop - span.upperBound }

    private func evenIcons(_ count: Int = 20, width: Double = 50) -> FakeBar {
        FakeBar(icons: (0..<count).map { (Double($0 + 1) * width + 200, width) })
    }

    private func placement(saved: Double? = nil, spare: Double? = nil) -> CameraPlacement {
        CameraPlacement(span: span, desktopWidth: desktop, savedPreferred: saved, settledSpare: spare)
    }

    /// Reads until nothing is left to do. Returns every place tried.
    @discardableResult
    private func settle(_ placement: inout CameraPlacement, on bar: FakeBar, file: StaticString = #filePath, line: UInt = #line) -> [Double] {
        var tried: [Double] = []
        var sent: Double?
        for _ in 0..<400 {
            switch placement.read(rightGap: bar.gap(at: placement.preferred)) {
            case .none:
                if let sent { XCTAssertEqual(sent, placement.width, "it must know the width it asked for", file: file, line: line) }
                return tried
            case .place(let preferred, let width):
                sent = width
                tried.append(preferred)
                XCTAssertGreaterThanOrEqual(preferred, CameraPlacement.nearest, "0 means the far left to macOS", file: file, line: line)
                XCTAssertGreaterThan(width, 0, file: file, line: line)
            case .resize(let width): sent = width
            case .readAgain: break
            }
        }
        XCTFail("never settled", file: file, line: line)
        return tried
    }

    /// Nothing under the camera: icons on the right start at its end or
    /// later, and the item reaches its left edge.
    private func assertClear(_ placement: CameraPlacement, on bar: FakeBar, file: StaticString = #filePath, line: UInt = #line) {
        let gap = bar.gap(at: placement.preferred)
        XCTAssertEqual(placement.outcome, .clear, file: file, line: line)
        XCTAssertLessThanOrEqual(gap, room + CameraPlacement.tolerance, file: file, line: line)
        XCTAssertLessThanOrEqual(desktop - gap - placement.width, span.lowerBound + CameraPlacement.tolerance, file: file, line: line)
    }

    func testTheFirstSearchEndsBesideTheCamera() {
        let bar = evenIcons()
        var p = placement()
        settle(&p, on: bar)
        assertClear(p, on: bar)
        XCTAssertLessThan(room - bar.gap(at: p.preferred), 50 + 6, "one more icon would have fitted")
    }

    // Finding 1: the number is not a distance, so one step of the overshoot may cross nothing.
    func testAWideIconOnTheRightIsAlwaysCured() {
        for grownBy in stride(from: 10.0, through: 640, by: 15) {
            // The numbers lie close together, far from where the icons are.
            var bar = FakeBar(icons: (0..<20).map { (600 + Double($0) * 3, 50) })
            var p = placement()
            settle(&p, on: bar)
            assertClear(p, on: bar)
            bar.icons[0].width += grownBy
            settle(&p, on: bar)
            assertClear(p, on: bar)
        }
    }

    /// Every move takes over a second, with icons under the camera on a bad one.
    func testARescueIsQuickAndWastesLittle() {
        var tries: [Int] = [], bad: [Int] = [], waste: [Double] = []
        for grownBy in stride(from: 10.0, through: 450, by: 5) {
            for offset in stride(from: 0.0, to: 50, by: 10) {
                var bar = evenIcons()
                bar.system += offset
                var p = placement()
                settle(&p, on: bar)
                bar.icons[0].width += grownBy
                let places = settle(&p, on: bar)
                assertClear(p, on: bar)
                tries.append(places.count)
                bad.append(places.filter { bar.gap(at: $0) > room }.count)
                waste.append(room - bar.gap(at: p.preferred))
            }
        }
        let n = Double(tries.count)
        print("RESCUE tries avg \(Double(tries.reduce(0, +)) / n) max \(tries.max()!), bad avg \(Double(bad.reduce(0, +)) / n) max \(bad.max()!), waste avg \(waste.reduce(0, +) / n) max \(waste.max()!)")
        XCTAssertLessThanOrEqual(tries.max()!, 7)
        XCTAssertLessThanOrEqual(bad.max()!, 4)
        XCTAssertLessThan(waste.max()!, 220)
    }

    /// The bar is squeezed for a while, then has its room back.
    func testItComesBackAfterATemporarySqueeze() {
        let bar = evenIcons()
        var p = placement()
        settle(&p, on: bar)
        for _ in 0..<40 { _ = p.read(rightGap: 2500) }
        settle(&p, on: bar)
        assertClear(p, on: bar)
        for _ in 0..<200 { _ = p.read(rightGap: bar.gap(at: p.preferred)) }
        settle(&p, on: bar)
        assertClear(p, on: bar)
        XCTAssertLessThan(room - bar.gap(at: p.preferred), 200)
    }

    func testAWideIconThatNeverFitsIsNotTriedForEver() {
        let bar = FakeBar(icons: [(100, 200), (300, 700)])
        var p = placement()
        settle(&p, on: bar)
        var moves = 0
        for _ in 0..<3600 { if case .place = p.read(rightGap: bar.gap(at: p.preferred)) { moves += 1 } }
        XCTAssertEqual(moves, 0)
    }

    /// macOS can be slow to move the item: the old slot is read a few times first.
    func testASlowMenuBarIsNotMisjudged() {
        let bar = evenIcons()
        var p = placement()
        var shown = bar.gap(at: p.preferred), late = 0, moves = 0
        for _ in 0..<200 {
            if late > 0 { late -= 1 } else { shown = bar.gap(at: p.preferred) }
            let action = p.read(rightGap: shown)
            if case .place = action { late = 4; moves += 1 }
            if action == .none { break }
        }
        assertClear(p, on: bar)
        XCTAssertLessThanOrEqual(moves, 4)
    }

    /// What makes the app look at once instead of at its next look a second later.
    func testAPushOrAShrinkingIconIsNoticedAtOnce() {
        var bar = evenIcons()
        var p = placement()
        settle(&p, on: bar)
        let still = bar.gap(at: p.preferred)
        XCTAssertFalse(p.isOff(rightGap: still))
        XCTAssertFalse(p.isOff(rightGap: still + 1), "a clock changing a digit is no reason")
        XCTAssertTrue(p.isOff(rightGap: still + 120))
        XCTAssertTrue(p.isOff(rightGap: still - 30), "icons on the left would slide under the camera")

        // Two readings that agree are enough to act, and then it is content.
        bar.icons[0].width += 120
        let pushed = bar.gap(at: p.preferred)
        XCTAssertEqual(p.read(rightGap: pushed), .readAgain)
        guard case .place = p.read(rightGap: pushed) else { return XCTFail("it must move at the second reading") }
        XCTAssertFalse(p.isOff(rightGap: pushed), "a search has its own looks")
        settle(&p, on: bar)
        XCTAssertFalse(p.isOff(rightGap: bar.gap(at: p.preferred)))
    }

    /// Once a place has cleared the camera after a push, no later try may
    /// uncover either side of it.
    func testARescueNeverUndoesItself() {
        for system in stride(from: 200.0, through: 250, by: 5) {
            for grownBy in stride(from: 10.0, through: 450, by: 10) {
                var bar = evenIcons()
                bar.system = system
                var p = placement()
                settle(&p, on: bar)
                bar.icons[0].width += grownBy
                var clear = false
                for _ in 0..<400 {
                    let action = p.read(rightGap: bar.gap(at: p.preferred))
                    if action == .none { break }
                    guard case .place = action else { continue }
                    let gap = bar.gap(at: p.preferred)
                    let rightClear = gap <= room, leftClear = desktop - gap - p.width <= span.lowerBound + 0.5
                    if clear { XCTAssertTrue(leftClear, "left side, system \(system), grown by \(grownBy)") }
                    if rightClear, leftClear { clear = true }
                }
                assertClear(p, on: bar)
            }
        }
    }

    /// The case Codex worked out: the first try was clear, and was left again.
    func testTheFirstClearPlaceAfterAPushIsKept() {
        var bar = evenIcons()
        bar.system = 215
        var p = placement()
        settle(&p, on: bar)
        bar.icons[0].width += 60
        XCTAssertEqual(settle(&p, on: bar).count, 1)
        assertClear(p, on: bar)
    }

    /// The old place and a restless icon together must not hold up a move.
    func testARestlessIconInTheOldPlaceIsActedOnSoon() {
        let bar = evenIcons()
        var p = placement(saved: 5000)
        XCTAssertEqual(p.read(rightGap: 1200), .readAgain)
        guard case .place = p.read(rightGap: 1200) else { return XCTFail("it must move") }
        var looks = 0
        while looks < 400 {
            looks += 1
            if case .place = p.read(rightGap: looks.isMultiple(of: 2) ? 1200 : 1197) { break }
        }
        XCTAssertLessThanOrEqual(looks, 25)
        settle(&p, on: bar)
        assertClear(p, on: bar)
    }

    /// Codex's second case: clear on both sides, though with much room unused.
    func testARoomyPlaceThatIsClearIsKeptToo() {
        var bar = FakeBar(icons: [(250, 50), (500, 200), (770, 200), (800, 220)])
        var p = placement()
        settle(&p, on: bar)
        bar.icons[0].width += 220
        XCTAssertEqual(settle(&p, on: bar).count, 1)
        assertClear(p, on: bar)
    }

    /// Readings that agree now and then must not start the wait afresh.
    func testAFlickeringOldPlaceIsActedOnSoon() {
        var p = placement(saved: 5000)
        _ = p.read(rightGap: 1200)
        _ = p.read(rightGap: 1200)
        var looks = 0
        outer: while looks < 400 {
            for turn in 0..<19 {
                looks += 1
                if case .place = p.read(rightGap: turn == 18 || !turn.isMultiple(of: 2) ? 1200 : 1197) { break outer }
            }
        }
        XCTAssertLessThanOrEqual(looks, 25)
    }

    /// Pushes come many times a second; only the clock may count as waiting.
    func testPushesDoNotCountAsTimePassing() {
        let bar = evenIcons()
        var p = placement(saved: 300, spare: nil)
        settle(&p, on: bar)
        for _ in 0..<40 { _ = p.read(rightGap: 2500) }
        settle(&p, on: bar)
        let gap = bar.gap(at: p.preferred)
        for _ in 0..<500 {
            if case .place = p.read(rightGap: gap, scheduled: false) { return XCTFail("a push started a search") }
        }
    }

    /// Nothing can be done at the far right, so it must not look without end.
    func testAFullMenuBarIsNotLookedAtWithoutEnd() {
        let bar = FakeBar(system: 900, icons: [(300, 50), (400, 50)])
        var p = placement()
        settle(&p, on: bar)
        XCTAssertEqual(p.outcome, .tooManyIcons)
        XCTAssertFalse(p.isOff(rightGap: bar.gap(at: p.preferred)))
    }

    func testNumbersFarBeyondTheScreenAreFound() {
        let bar = FakeBar(icons: (0..<12).map { (2000 + Double($0) * 400, 80) })
        var p = placement()
        settle(&p, on: bar)
        assertClear(p, on: bar)
    }

    func testWhenNothingFitsItEndsAtTheFarRightAndSaysSo() {
        let bar = FakeBar(system: 900, icons: [(300, 50), (400, 50)])
        var p = placement()
        let tried = settle(&p, on: bar)
        XCTAssertEqual(p.outcome, .tooManyIcons)
        XCTAssertEqual(p.preferred, CameraPlacement.nearest)
        XCTAssertLessThan(tried.count, 15)
        // Still as wide as it can be: icons on the left end at the camera.
        XCTAssertEqual(desktop - 900 - p.width, span.lowerBound, accuracy: 2)
        XCTAssertEqual(settle(&p, on: bar), [], "it must not keep jumping")
        // Room again: clear without being moved.
        var roomier = bar
        roomier.system = 300
        settle(&p, on: roomier)
        assertClear(p, on: roomier)
    }

    // Finding 2: the saved number must not creep up from one search to the next.
    func testRepeatedSearchesEndAtTheSamePlace() {
        let bar = FakeBar(icons: [(100, 200), (300, 200), (5000, 400)])
        var saved: Double?
        var ends: [Double] = []
        for _ in 0..<6 {
            var p = placement(saved: saved) // no settled spare, so it searches each time
            settle(&p, on: bar)
            assertClear(p, on: bar)
            saved = p.preferred
            ends.append(p.preferred)
        }
        XCTAssertEqual(Set(ends).count, 1, "\(ends)")
    }

    func testTheSameRoomAsLastTimeIsNotSearchedAgain() {
        let bar = FakeBar(icons: [(100, 200), (300, 200), (5000, 400)])
        var first = placement()
        settle(&first, on: bar)
        var second = placement(saved: first.preferred, spare: first.settledSpare)
        XCTAssertEqual(settle(&second, on: bar), [])
        assertClear(second, on: bar)
    }

    // Finding 3: no try may be narrower than the camera, or icons on the left slide under it.
    func testTheItemIsNeverNarrowerThanTheCameraDuringASearch() {
        var bar = evenIcons()
        var p = placement()
        XCTAssertGreaterThanOrEqual(p.width, span.upperBound - span.lowerBound)
        for round in 0..<2 {
            for _ in 0..<200 {
                let action = p.read(rightGap: bar.gap(at: p.preferred))
                if action == .none { break }
                if case .place(_, let width) = action {
                    XCTAssertGreaterThanOrEqual(width, span.upperBound - span.lowerBound)
                }
            }
            if round == 0 { bar.icons[0].width += 120 }
        }
        assertClear(p, on: bar)
    }

    // Finding 4: a clock gaining a digit must not start a search.
    func testASmallChangeOnTheRightDoesNotMoveTheItem() {
        var bar = evenIcons()
        bar.system = 195 // the icons then end 6 pt from the camera
        var p = placement()
        settle(&p, on: bar)
        XCTAssertEqual(room - bar.gap(at: p.preferred), 6)
        for change in [8.0, -8, 5, -5, 9, -9] {
            bar.system += change
            XCTAssertEqual(settle(&p, on: bar), [], "a change of \(change) pt")
            assertClear(p, on: bar)
        }
    }

    func testAnIconThatKeepsOutgrowingItsRoomGetsMoreRoom() {
        var bar = evenIcons()
        var p = placement()
        settle(&p, on: bar)
        var moves = 0
        for round in 0..<20 {
            bar.system = round.isMultiple(of: 2) ? 230 : 200
            moves += settle(&p, on: bar).isEmpty ? 0 : 1
            assertClear(p, on: bar)
        }
        XCTAssertLessThanOrEqual(moves, 2)
    }

    // Finding 5: one odd reading is not acted on.
    func testASingleOddReadingChangesNothing() {
        let bar = evenIcons()
        var p = placement()
        settle(&p, on: bar)
        let place = p.preferred, width = p.width
        XCTAssertEqual(p.read(rightGap: 1500), .readAgain)
        settle(&p, on: bar)
        XCTAssertEqual(p.preferred, place)
        XCTAssertEqual(p.width, width)
    }

    func testAnIconThatNeverHoldsStillDoesNotStopTheSearch() {
        var bar = evenIcons()
        var p = placement(saved: 5000)
        for turn in 0..<600 {
            bar.system = turn.isMultiple(of: 2) ? 200 : 203
            _ = p.read(rightGap: bar.gap(at: p.preferred))
        }
        XCTAssertEqual(p.outcome, .clear)
        XCTAssertLessThanOrEqual(bar.gap(at: p.preferred), room + CameraPlacement.tolerance)
    }

    func testRandomMenuBarsAreAlwaysCleared() {
        var random = Seeded(state: 20261227)
        for _ in 0..<2000 {
            var bar = FakeBar(icons: (0..<Int.random(in: 0...25, using: &random)).map { _ in
                (Double.random(in: 1.5...3000, using: &random).rounded(), Double.random(in: 24...140, using: &random).rounded())
            })
            var p = placement(saved: Bool.random(using: &random) ? Double.random(in: 1...4000, using: &random) : nil)
            settle(&p, on: bar)
            assertClear(p, on: bar)
            if !bar.icons.isEmpty {
                bar.icons[Int.random(in: 0..<bar.icons.count, using: &random)].width += Double.random(in: 0...300, using: &random)
                settle(&p, on: bar)
                assertClear(p, on: bar)
            }
        }
    }
}
