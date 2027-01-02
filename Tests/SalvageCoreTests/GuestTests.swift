import CoreGraphics
import XCTest
@testable import SalvageCore

final class GuestTests: XCTestCase {
    /// A panel with damage along the left and bottom edges.
    private let panel = CGRect(x: -1440, y: 1148, width: 1440, height: 932)
    private let map = GuestMap(
        desktop: CGRect(x: 0, y: 0, width: 1840, height: 1148),
        area: GuestMap.area(
            panelBounds: CGRect(x: -1440, y: 1148, width: 1440, height: 932),
            panel: PixelSize(width: 2880, height: 1864),
            safe: PixelRect(x: 118, y: 0, width: 2762, height: 1722)
        )
    )

    func testOnlyOrdinaryWindowsThatHideAreGuests() {
        XCTAssertTrue(GuestRule.isGuest(sharing: 0, level: 0))
        XCTAssertTrue(GuestRule.isGuest(sharing: 0, level: 8))
        XCTAssertFalse(GuestRule.isGuest(sharing: 1, level: 0))
        XCTAssertFalse(GuestRule.isGuest(sharing: 0, level: 8, owner: "com.apple.SecurityAgent"))
    }

    func testHighWindowsThatHideAreGuestsOnceConfirmed() {
        for level in [25, 101, 1000, 1001] {
            XCTAssertTrue(GuestRule.isGuest(sharing: 0, level: level, owner: "org.example.notes"))
            XCTAssertTrue(GuestRule.isGuest(sharing: 0, level: level))
            XCTAssertFalse(GuestRule.isGuest(sharing: 1, level: level, owner: "org.example.notes"))
            XCTAssertFalse(GuestRule.isGuest(sharing: 0, level: level, owner: "com.apple.dock"))
            XCTAssertFalse(GuestRule.isGuest(sharing: 0, level: level, owner: "com.apple.SecurityAgent"))
            XCTAssertTrue(GuestRule.needsConfirming(level: level))
        }
        XCTAssertFalse(GuestRule.needsConfirming(level: 8))
        XCTAssertFalse(GuestRule.isGuest(sharing: 0, level: 1500))
        XCTAssertFalse(GuestRule.isGuest(sharing: 0, level: -1))
        XCTAssertFalse(GuestRule.coversPicture(level: 101))
        XCTAssertTrue(GuestRule.coversPicture(level: 1001))
    }

    func testAHighWindowOverTheWholeDisplayIsAVeil() {
        XCTAssertTrue(GuestRule.isVeil(map.desktop, level: 1001, display: map.desktop))
        XCTAssertFalse(GuestRule.isVeil(map.desktop, level: 0, display: map.desktop))
        XCTAssertFalse(GuestRule.isVeil(CGRect(x: 0, y: 0, width: 1840, height: 400), level: 1001, display: map.desktop))
    }

    func testAWindowStepsAsideForAPasswordBox() {
        let box = CGRect(x: -900, y: 1400, width: 300, height: 250)
        let window = CGRect(x: -1000, y: 1350, width: 500, height: 400)
        let moved = GuestMap.aside(window, from: [box], in: map.area)
        XCTAssertEqual(moved.size, window.size)
        XCTAssertFalse(moved.intersects(box))
        XCTAssertTrue(GuestMap.fits(moved, in: map.area))
        // Too big to fit beside it: it shrinks.
        let small = GuestMap.aside(CGRect(x: -1300, y: 1160, width: 1200, height: 800), from: [box], in: map.area)
        XCTAssertFalse(small.intersects(box))
        XCTAssertTrue(GuestMap.fits(small, in: map.area))
        // Not in the way: it stays.
        let clear = CGRect(x: -400, y: 1200, width: 300, height: 200)
        XCTAssertEqual(GuestMap.aside(clear, from: [box], in: map.area), clear)
    }

    func testAWindowThatWillNotShrinkHangsOverTheEdge() {
        let room = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let boxes = [CGRect(x: 400, y: 200, width: 200, height: 200)]
        let moved = GuestMap.beside(CGRect(x: 100, y: 100, width: 800, height: 600), boxes, in: room)
        XCTAssertEqual(moved.size, CGSize(width: 800, height: 600))
        XCTAssertFalse(moved.intersects(boxes[0]))
        XCTAssertEqual(moved.origin, CGPoint(x: 100, y: 412))
    }

    func testAWindowStepsAsideForAllBoxesAtOnce() {
        let room = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let boxes = [CGRect(x: 300, y: 300, width: 200, height: 200), CGRect(x: 650, y: 300, width: 200, height: 200)]
        let moved = GuestMap.aside(CGRect(x: 250, y: 200, width: 500, height: 400), from: boxes, in: room)
        XCTAssertFalse(boxes.contains { $0.intersects(moved) })
        XCTAssertTrue(GuestMap.fits(moved, in: room, slack: 0))
        // No room at all: it stays inside.
        XCTAssertEqual(GuestMap.aside(room, from: [room], in: room), room)
    }

    func testTheAreaLeavesOutTheDamagedStrips() {
        XCTAssertEqual(map.area, CGRect(x: -1381, y: 1148, width: 1381, height: 861))
    }

    func testPointsGoThereAndBack() {
        XCTAssertEqual(map.toPanel(CGPoint(x: 920, y: 574)), CGPoint(x: -690.5, y: 1578.5))
        let back = map.toDesktop(map.toPanel(CGPoint(x: 300, y: 900)))
        XCTAssertEqual(back.x, 300, accuracy: 0.001)
        XCTAssertEqual(back.y, 900, accuracy: 0.001)
    }

    func testAWindowKeepsItsCentreAndSize() {
        let placed = map.placed(CGRect(x: 520, y: 274, width: 800, height: 600), in: map.area)
        XCTAssertEqual(placed.size, CGSize(width: 800, height: 600))
        XCTAssertEqual(placed.midX, -690.5, accuracy: 1)
        XCTAssertEqual(placed.midY, 1578.5, accuracy: 1)
    }

    func testAWindowNeverReachesTheDamagedStrips() {
        let corner = map.placed(CGRect(x: 0, y: 648, width: 700, height: 500), in: map.area)
        XCTAssertTrue(map.area.contains(corner))
        let huge = map.placed(CGRect(x: 0, y: 0, width: 1840, height: 1148), in: map.area)
        XCTAssertTrue(GuestMap.fits(huge, in: map.area, slack: 0))
        XCTAssertFalse(GuestMap.fits(panel, in: map.area))
    }

    func testThePointerMovesOntoAGuestAndOffAgain() {
        var pointer = GuestPointer()
        let hole = CGRect(x: -1000, y: 1400, width: 600, height: 400)
        func step(_ p: CGPoint, down: Bool = false) -> CGPoint? {
            pointer.step(at: p, buttonDown: down, panel: panel, map: map, holes: [hole])
        }
        XCTAssertNil(step(map.toDesktop(CGPoint(x: -1100, y: 1500))), "beside the guest")
        let over = CGPoint(x: -700, y: 1600)
        XCTAssertNil(step(map.toDesktop(over), down: true), "a drag on the desktop stays there")
        let onto = step(map.toDesktop(over))
        XCTAssertEqual(onto?.x ?? 0, over.x, accuracy: 0.001)
        XCTAssertEqual(onto?.y ?? 0, over.y, accuracy: 0.001)
        XCTAssertNil(step(over))
        // Off its left edge: the pointer goes on at the same place in the picture.
        let left = CGPoint(x: -1005, y: 1600)
        let off = step(left)
        XCTAssertEqual(off?.x ?? 0, map.toDesktop(left).x, accuracy: 0.001)
        XCTAssertEqual(off?.y ?? 0, map.toDesktop(left).y, accuracy: 0.001)
        XCTAssertNil(step(off ?? .zero), "it does not jump straight back")
    }

    func testDraggingAGuestKeepsThePointerInTheWorkingArea() {
        var pointer = GuestPointer()
        let hole = CGRect(x: -1000, y: 1400, width: 600, height: 400)
        _ = pointer.step(at: CGPoint(x: -700, y: 1410), buttonDown: true, panel: panel, map: map, holes: [hole])
        XCTAssertNil(pointer.step(at: CGPoint(x: -700, y: 1300), buttonDown: true, panel: panel, map: map, holes: [hole]))
        let stopped = pointer.step(at: CGPoint(x: -1430, y: 2070), buttonDown: true, panel: panel, map: map, holes: [hole])
        XCTAssertTrue(map.area.contains(stopped ?? .zero))
    }

    func testAStrayPointerStillGoesToTheNearestSpot() {
        // The corner where the panel touches the desktop, with no guest.
        var pointer = GuestPointer()
        let back = pointer.step(at: CGPoint(x: -3, y: 1150), buttonDown: false, panel: panel, map: map, holes: [])
        XCTAssertEqual(back, CGPoint(x: 4, y: 1144))
        XCTAssertNil(pointer.step(at: CGPoint(x: 500, y: 500), buttonDown: false, panel: panel, map: map, holes: []))
    }
}
