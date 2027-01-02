import XCTest
@testable import SalvageCore

final class SafeAreaTests: XCTestCase {
    let panel = PixelSize(width: 2880, height: 1864)

    func testRectRemovesMargins() {
        let rect = SafeArea.rect(panel: panel, margins: Margins(left: 336, right: 0, top: 64, bottom: 560))
        XCTAssertEqual(rect, PixelRect(x: 336, y: 64, width: 2544, height: 1240))
    }

    func testMarginsAreMadeEvenAndNonNegative() {
        let m = SafeArea.clamp(Margins(left: 301, right: -20, top: 7, bottom: 99), panel: panel)
        XCTAssertEqual(m, Margins(left: 300, right: 0, top: 6, bottom: 98))
    }

    func testOversizedMarginsStillLeaveTheMinimumArea() {
        let m = SafeArea.clamp(Margins(left: 5000, right: 5000, top: 5000, bottom: 5000), panel: panel)
        let rect = SafeArea.rect(panel: panel, margins: m)
        XCTAssertGreaterThanOrEqual(rect.width, SafeArea.minimumSize.width)
        XCTAssertGreaterThanOrEqual(rect.height, SafeArea.minimumSize.height)
        XCTAssertLessThanOrEqual(rect.x + rect.width, panel.width)
        XCTAssertLessThanOrEqual(rect.y + rect.height, panel.height)
    }

    func testSharpestDensityIsTwoPixelsPerPoint() {
        let safe = PixelRect(x: 336, y: 64, width: 2544, height: 1240)
        XCTAssertEqual(SafeArea.virtualPointSize(safe: safe, density: 1), PixelSize(width: 1272, height: 620))
    }

    func testHigherDensityGivesMoreRoomAndEvenSizes() {
        let safe = PixelRect(x: 336, y: 64, width: 2544, height: 1240)
        let size = SafeArea.virtualPointSize(safe: safe, density: 4.0 / 3.0)
        XCTAssertEqual(size, PixelSize(width: 1696, height: 826))
        XCTAssertEqual(size.width % 2, 0)
        XCTAssertEqual(size.height % 2, 0)
    }

    func testDensityIsBounded() {
        let safe = PixelRect(x: 0, y: 0, width: 2000, height: 1000)
        XCTAssertEqual(SafeArea.virtualPointSize(safe: safe, density: 0.2), PixelSize(width: 1000, height: 500))
        XCTAssertEqual(SafeArea.virtualPointSize(safe: safe, density: 9), PixelSize(width: 2000, height: 1000))
    }

    func testSignatureChangesWithLayout() {
        let a = SafeArea.signature(panel: panel, margins: Margins(left: 336, bottom: 560), density: 1.333)
        let b = SafeArea.signature(panel: panel, margins: Margins(left: 338, bottom: 560), density: 1.333)
        let c = SafeArea.signature(panel: panel, margins: Margins(left: 336, bottom: 560), density: 1.0)
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(a, SafeArea.signature(panel: panel, margins: Margins(left: 337, bottom: 561), density: 1.333))
    }
}

final class ArrangementTests: XCTestCase {
    let builtinOld = CGRect(x: 0, y: 0, width: 1920, height: 1243)
    let builtinNew = CGSize(width: 1440, height: 932)
    let virtual = CGSize(width: 1696, height: 826)

    private func touchesOnlyAtCorner(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width == 0 && i.height == 0
    }

    func testLaptopAloneParksPanelAtCorner() {
        let plan = Arrangement.plan(builtinOld: builtinOld, builtinNewSize: builtinNew, others: [], virtualSize: virtual)
        XCTAssertEqual(plan.virtualFrame, CGRect(origin: .zero, size: virtual))
        let panel = CGRect(origin: plan.builtinOrigin, size: builtinNew)
        XCTAssertTrue(touchesOnlyAtCorner(panel, plan.virtualFrame))
        XCTAssertTrue(plan.others.isEmpty)
    }

    func testExternalOnTheRightStaysOnTheRight() {
        // The arrangement on the target Mac: a 1080p monitor to the right, 163 points down.
        let external = DisplayBox(id: 2, frame: CGRect(x: 1920, y: 163, width: 1920, height: 1080))
        let plan = Arrangement.plan(builtinOld: builtinOld, builtinNewSize: builtinNew, others: [external], virtualSize: virtual)
        let origin = try! XCTUnwrap(plan.others[2])
        XCTAssertEqual(origin.x, virtual.width)
        XCTAssertEqual(origin.y, 163)
        let ext = CGRect(origin: origin, size: external.frame.size)
        let panel = CGRect(origin: plan.builtinOrigin, size: builtinNew)
        XCTAssertTrue(ext.intersection(panel).isNull || ext.intersection(panel).width == 0 || ext.intersection(panel).height == 0)
        XCTAssertTrue(touchesOnlyAtCorner(panel, plan.virtualFrame))
        // Shares a real edge with the virtual desktop so the pointer can cross.
        XCTAssertGreaterThan(min(ext.maxY, virtual.height) - max(ext.minY, 0), 60)
    }

    func testExternalAboveStaysAbove() {
        let external = DisplayBox(id: 7, frame: CGRect(x: -200, y: -1080, width: 1920, height: 1080))
        let plan = Arrangement.plan(builtinOld: builtinOld, builtinNewSize: builtinNew, others: [external], virtualSize: virtual)
        let origin = try! XCTUnwrap(plan.others[7])
        XCTAssertEqual(origin.y, -1080)
        XCTAssertEqual(origin.x, -200)
    }

    func testExternalFarOffsetIsPulledBackToShareAnEdge() {
        // Sat beside the lower part of the old, taller panel: would no longer touch the shorter desktop.
        let external = DisplayBox(id: 3, frame: CGRect(x: 1920, y: 1100, width: 1920, height: 1080))
        let plan = Arrangement.plan(builtinOld: builtinOld, builtinNewSize: builtinNew, others: [external], virtualSize: virtual)
        let origin = try! XCTUnwrap(plan.others[3])
        XCTAssertLessThanOrEqual(origin.y, virtual.height - 80)
    }

    func testTwoExternalsOnTheSameSideDoNotOverlap() {
        let a = DisplayBox(id: 2, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
        let b = DisplayBox(id: 3, frame: CGRect(x: 3840, y: 0, width: 1920, height: 1080))
        let plan = Arrangement.plan(builtinOld: builtinOld, builtinNewSize: builtinNew, others: [a, b], virtualSize: virtual)
        let fa = CGRect(origin: plan.others[2]!, size: a.frame.size)
        let fb = CGRect(origin: plan.others[3]!, size: b.frame.size)
        let i = fa.intersection(fb)
        XCTAssertTrue(i.isNull || i.width == 0 || i.height == 0)
    }

    func testPanelAvoidsExternalBelow() {
        let external = DisplayBox(id: 4, frame: CGRect(x: -400, y: 1243, width: 2560, height: 1440))
        let plan = Arrangement.plan(builtinOld: builtinOld, builtinNewSize: builtinNew, others: [external], virtualSize: virtual)
        let ext = CGRect(origin: plan.others[4]!, size: external.frame.size)
        let panel = CGRect(origin: plan.builtinOrigin, size: builtinNew)
        let i = ext.intersection(panel)
        XCTAssertTrue(i.isNull || i.width == 0 || i.height == 0)
    }

    func testExternalMainDisplayStaysAtTheOrigin() {
        // The monitor holds the menu bar; the laptop sits to its left.
        let laptop = CGRect(x: -1920, y: 0, width: 1920, height: 1243)
        let monitor = DisplayBox(id: 2, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let plan = Arrangement.plan(builtinOld: laptop, builtinNewSize: builtinNew, others: [monitor], virtualSize: virtual, mainOther: 2)
        XCTAssertEqual(plan.others[2], .zero)
        XCTAssertEqual(plan.virtualFrame, CGRect(x: -virtual.width, y: 0, width: virtual.width, height: virtual.height))
        let panel = CGRect(origin: plan.builtinOrigin, size: builtinNew)
        XCTAssertTrue(touchesOnlyAtCorner(panel, plan.virtualFrame))
        let i = panel.intersection(CGRect(origin: .zero, size: monitor.frame.size))
        XCTAssertTrue(i.isNull || i.width == 0 || i.height == 0)
    }

    func testNearestPointClampsIntoBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1696, height: 826)
        XCTAssertEqual(Arrangement.nearestPoint(to: CGPoint(x: -300, y: 900), in: bounds), CGPoint(x: 2, y: 824))
        XCTAssertEqual(Arrangement.nearestPoint(to: CGPoint(x: 500, y: 400), in: bounds), CGPoint(x: 500, y: 400))
    }
}

final class WindowPlacementTests: XCTestCase {
    // The panel while the working area is on, and the desktop beside it.
    let panel = CGRect(x: -1440, y: 826, width: 1440, height: 932)
    let desktop = CGRect(x: 0, y: 0, width: 1696, height: 826)

    func testWindowThatFitsKeepsItsSize() {
        let moved = WindowPlacement.moved(CGRect(x: -1300, y: 900, width: 800, height: 500), from: panel, into: desktop)
        XCTAssertEqual(moved.size, CGSize(width: 800, height: 500))
        XCTAssertTrue(desktop.contains(moved))
        XCTAssertGreaterThanOrEqual(moved.minY, 34)
    }

    func testWindowAtTheRightEdgeStaysAtTheRightEdge() {
        let moved = WindowPlacement.moved(CGRect(x: -600, y: 826, width: 600, height: 400), from: panel, into: desktop)
        XCTAssertEqual(moved.maxX, desktop.maxX)
        XCTAssertEqual(moved.minY, 34)
    }

    func testWindowAtTheBottomLeftStaysAtTheBottomLeft() {
        let moved = WindowPlacement.moved(CGRect(x: -1440, y: 1358, width: 500, height: 400), from: panel, into: desktop)
        XCTAssertEqual(moved.minX, desktop.minX)
        XCTAssertEqual(moved.maxY, desktop.maxY)
    }

    func testOversizedWindowIsShrunkToFit() {
        let moved = WindowPlacement.moved(CGRect(x: -1440, y: 826, width: 1440, height: 932), from: panel, into: desktop)
        XCTAssertEqual(moved, CGRect(x: 0, y: 34, width: 1440, height: 792))
        XCTAssertTrue(desktop.contains(moved))
    }

    func testWindowHangingOffThePanelStillLandsInside() {
        let moved = WindowPlacement.moved(CGRect(x: -1600, y: 1500, width: 700, height: 500), from: panel, into: desktop)
        XCTAssertTrue(desktop.contains(moved))
    }
}

final class ConfirmedAreaTests: XCTestCase {
    func testTheConfirmedAreaIsReadBackFromItsSignature() {
        let margins = Margins(left: 124, right: 0, top: 0, bottom: 178)
        let signature = SafeArea.signature(panel: PixelSize(width: 2880, height: 1864), margins: margins, density: 1.3333)
        let read = SafeArea.confirmed(signature)
        XCTAssertEqual(read?.margins, margins)
        XCTAssertEqual(read?.density, 1333)
    }

    func testADamagedSignatureIsIgnored() {
        for text in ["", "2880x1864", "2880x1864|1,2,3|1333", "2880x1864|1,2,3,4|x", "a|b|c|d"] {
            XCTAssertNil(SafeArea.confirmed(text), text)
        }
    }
}

final class StrayRuleTests: XCTestCase {
    private let window = Stray(pid: 1, isPrompt: false)
    private let prompt = Stray(pid: 1, isPrompt: true)

    func testQuickLooksLeaveThreeTriesForAWindowOfTheSameApp() {
        var attempts = MoveAttempts()
        // Accessibility may have returned no windows on any of these looks.
        for _ in 0..<3 {
            XCTAssertEqual(attempts.toTry([window, prompt], promptsOnly: true), [1])
        }
        for _ in 0..<3 {
            XCTAssertEqual(attempts.toTry([window], promptsOnly: false), [1])
        }
        XCTAssertEqual(attempts.toTry([window], promptsOnly: false), [])
    }

    func testANewPromptGetsFreshTriesWhileAnOrdinaryWindowStays() {
        var attempts = MoveAttempts()
        for _ in 0..<20 {
            XCTAssertEqual(attempts.toTry([window, prompt], promptsOnly: true), [1])
        }
        XCTAssertEqual(attempts.toTry([window, prompt], promptsOnly: true), [])
        XCTAssertEqual(attempts.toTry([window], promptsOnly: true), [])
        XCTAssertEqual(attempts.toTry([window, prompt], promptsOnly: true), [1])
    }

    func testAPasswordBoxAboveThePictureIsMoved() {
        // Level 1000 is what macOS 27 gives it, the same as the picture.
        XCTAssertTrue(StrayRule.belongsOnDesktop(level: 1000, owner: "com.apple.SecurityAgent"))
        XCTAssertTrue(StrayRule.isPrompt(level: 1000, owner: "com.apple.LocalAuthentication.UIAgent"))
    }

    func testOrdinaryWindowsAreMovedAndAreNoPrompts() {
        XCTAssertTrue(StrayRule.belongsOnDesktop(level: 0, owner: nil))
        XCTAssertFalse(StrayRule.isPrompt(level: 0, owner: "com.apple.SecurityAgent"))
    }

    func testOtherFloatingWindowsAreLeftAlone() {
        XCTAssertFalse(StrayRule.belongsOnDesktop(level: 1000, owner: "local.screensalvage.app"))
        XCTAssertFalse(StrayRule.belongsOnDesktop(level: 25, owner: "com.apple.controlcenter"))
        XCTAssertFalse(StrayRule.belongsOnDesktop(level: 1000, owner: nil))
    }

    func testTheQuickLookForPromptsLeavesOrdinaryWindowsTheirTries() {
        // App 1 has an ordinary window on the panel, app 2 is asking something.
        let both = [window, Stray(pid: 2, isPrompt: true)]
        var attempts = MoveAttempts()
        XCTAssertEqual(attempts.toTry(both, promptsOnly: true), [2])
        XCTAssertEqual(attempts.toTry(both, promptsOnly: false), [1, 2])
        XCTAssertEqual(attempts.toTry([window], promptsOnly: true), [])
    }

    func testAPromptGetsMoreTriesThanAWindow() {
        let both = [window, Stray(pid: 2, isPrompt: true)]
        var attempts = MoveAttempts()
        for _ in 0..<3 {
            XCTAssertEqual(attempts.toTry(both, promptsOnly: false), [1, 2])
        }
        XCTAssertEqual(attempts.toTry(both, promptsOnly: false), [2])
    }

    func testAFullSweepCountsEachKindOnceAndTriesTheAppOnce() {
        let both = [window, window, prompt]
        var attempts = MoveAttempts()
        for _ in 0..<18 {
            XCTAssertEqual(attempts.toTry(both, promptsOnly: true), [1])
        }
        for _ in 0..<2 {
            XCTAssertEqual(attempts.toTry(both, promptsOnly: false), [1])
        }
        XCTAssertEqual(attempts.toTry(both, promptsOnly: true), [])
        XCTAssertEqual(attempts.toTry(both, promptsOnly: false), [1])
        XCTAssertEqual(attempts.toTry(both, promptsOnly: false), [])
    }
}

final class SurvivalTests: XCTestCase {
    func testAFailedSwitchOnIsTriedTwiceMoreThenGivenUp() {
        XCTAssertEqual(RetryPolicy.delay(afterFailures: 1), 4)
        XCTAssertEqual(RetryPolicy.delay(afterFailures: 2), 12)
        XCTAssertNil(RetryPolicy.delay(afterFailures: 3))
        XCTAssertNil(RetryPolicy.delay(afterFailures: 9))
    }

    func testAStopFromTheSharingMenuIsUndoneOnce() {
        XCTAssertTrue(StopReturn.comesBack(confirmed: true, sinceLastReturn: nil))
        XCTAssertFalse(StopReturn.comesBack(confirmed: true, sinceLastReturn: 5), "a second stop is meant")
        XCTAssertFalse(StopReturn.comesBack(confirmed: true, sinceLastReturn: 59.9))
        XCTAssertTrue(StopReturn.comesBack(confirmed: true, sinceLastReturn: 60))
        XCTAssertTrue(StopReturn.comesBack(confirmed: true, sinceLastReturn: -30), "the clock was set back")
    }

    func testAStopWhileTheLayoutIsUnconfirmedStaysOff() {
        XCTAssertFalse(StopReturn.comesBack(confirmed: false, sinceLastReturn: nil))
        XCTAssertFalse(StopReturn.comesBack(confirmed: false, sinceLastReturn: 600))
    }

    func testACleanEndClearsTheCount() {
        let verdict = CrashLoop.record(previousEndedCleanly: true, recent: [100, 110], now: 120)
        XCTAssertEqual(verdict, CrashLoop.Verdict(recent: [], holdOff: false))
    }

    func testOneCrashOrAPowerCutDoesNotHoldOff() {
        let verdict = CrashLoop.record(previousEndedCleanly: false, recent: [], now: 1000)
        XCTAssertEqual(verdict, CrashLoop.Verdict(recent: [1000], holdOff: false))
    }

    func testThreeUncleanStartsInARowHoldOffAndStartAfresh() {
        var recent: [TimeInterval] = []
        var holdOff = false
        for now in [1000.0, 1015, 1030] {
            let verdict = CrashLoop.record(previousEndedCleanly: false, recent: recent, now: now)
            recent = verdict.recent
            holdOff = verdict.holdOff
        }
        XCTAssertTrue(holdOff)
        XCTAssertEqual(recent, [])
        // The start after that tries again.
        XCTAssertFalse(CrashLoop.record(previousEndedCleanly: false, recent: recent, now: 1045).holdOff)
    }

    func testOldCrashesDoNotCount() {
        // Two crashes last week and one now are not a loop.
        let verdict = CrashLoop.record(previousEndedCleanly: false, recent: [10, 20], now: 10 + CrashLoop.window + 500)
        XCTAssertFalse(verdict.holdOff)
        XCTAssertEqual(verdict.recent.count, 1)
    }

    func testAClockSetBackwardsDoesNotCountOldEntries() {
        let verdict = CrashLoop.record(previousEndedCleanly: false, recent: [5000, 5010], now: 1000)
        XCTAssertFalse(verdict.holdOff)
        XCTAssertEqual(verdict.recent, [1000])
    }
}

final class StreamWatchTests: XCTestCase {
    func testPicturesArrivingIsFine() {
        XCTAssertEqual(StreamWatch.step(silence: 0.02, sincePoke: nil, sinceRestart: 1000, restarts: 0), .fine)
        XCTAssertEqual(StreamWatch.step(silence: 4.9, sincePoke: nil, sinceRestart: 1000, restarts: 2), .fine)
    }

    func testAStillScreenIsAskedForASignOfLifeNotRestarted() {
        // Measured on a still display: macOS stops calling back after about ten seconds.
        XCTAssertEqual(StreamWatch.step(silence: 5.9, sincePoke: nil, sinceRestart: 1000, restarts: 0), .poke)
    }

    func testTheAnswerIsGivenThreeSeconds() {
        XCTAssertEqual(StreamWatch.step(silence: 7.9, sincePoke: 2.0, sinceRestart: 1000, restarts: 0), .wait)
        XCTAssertEqual(StreamWatch.step(silence: 9.9, sincePoke: 4.0, sinceRestart: 1000, restarts: 0), .restart)
    }

    func testAnAnsweredPokeIsFineAgain() {
        // The poke drew a picture, so silence is back near zero.
        XCTAssertEqual(StreamWatch.step(silence: 0.01, sincePoke: 2.0, sinceRestart: 1000, restarts: 0), .fine)
    }

    func testAFreshStreamIsLeftAloneAtFirst() {
        XCTAssertEqual(StreamWatch.step(silence: 8, sincePoke: nil, sinceRestart: 6, restarts: 1), .wait)
        XCTAssertEqual(StreamWatch.step(silence: 14, sincePoke: nil, sinceRestart: 13, restarts: 1), .poke)
    }

    func testTwoRestartsWithoutAPictureGiveUp() {
        XCTAssertEqual(StreamWatch.step(silence: 30, sincePoke: 3.5, sinceRestart: 13, restarts: 1), .restart)
        XCTAssertEqual(StreamWatch.step(silence: 30, sincePoke: 3.5, sinceRestart: 13, restarts: 2), .giveUp)
    }

    func testAStillScreenNeverReachesARestartWhileAnswered() {
        // An hour of a still screen, looked at every 2 s as the app does. A
        // live stream answers each sign-of-life request within one look.
        var silence: TimeInterval = 0
        var sincePoke: TimeInterval?
        var steps: Set<String> = []
        for _ in 0..<1800 {
            if sincePoke != nil {
                // The picture asked for at the last look has arrived.
                silence = 0.5
            } else {
                silence += 2
            }
            if let waited = sincePoke { sincePoke = waited + 2 }
            switch StreamWatch.step(silence: silence, sincePoke: sincePoke, sinceRestart: 10_000, restarts: 0) {
            case .fine: sincePoke = nil; steps.insert("fine")
            case .poke: sincePoke = 0; steps.insert("poke")
            case .wait: steps.insert("wait")
            case .restart: steps.insert("restart")
            case .giveUp: steps.insert("giveUp")
            }
        }
        XCTAssertEqual(steps, ["fine", "poke"])
    }

    func testAStillScreenWithADeadStreamIsRestartedAndThenGivenUp() {
        // The same hour, but nothing ever answers.
        var silence: TimeInterval = 0
        var sincePoke: TimeInterval?
        var sinceRestart: TimeInterval = 10_000
        var restarts = 0
        var gaveUpAfter: TimeInterval?
        var elapsed: TimeInterval = 0
        while elapsed < 3600, gaveUpAfter == nil {
            elapsed += 2
            silence += 2
            sinceRestart += 2
            if let waited = sincePoke { sincePoke = waited + 2 }
            switch StreamWatch.step(silence: silence, sincePoke: sincePoke, sinceRestart: sinceRestart, restarts: restarts) {
            case .fine, .wait: break
            case .poke: sincePoke = 0
            case .restart: restarts += 1; sinceRestart = 0; sincePoke = nil
            case .giveUp: gaveUpAfter = elapsed
            }
        }
        XCTAssertEqual(restarts, StreamWatch.restartLimit)
        // Long enough not to act on a hiccup, short enough to matter.
        XCTAssertNotNil(gaveUpAfter)
        XCTAssertGreaterThan(gaveUpAfter ?? 0, 20)
        XCTAssertLessThan(gaveUpAfter ?? .infinity, 90)
    }
}

final class BaselineTests: XCTestCase {
    private let panel = CGRect(x: 0, y: 0, width: 1920, height: 1243)
    private let lenovo = DisplayBox(id: 2, frame: CGRect(x: 1920, y: 163, width: 1920, height: 1080))

    /// From a live run on 26 Dec 2026: a third monitor (#58) appeared while
    /// the working area was on. When planning started again the panel was
    /// still parked and #58 had become the main display by accident, and the
    /// plan made #58 the main display. The frames below are the last ones
    /// logged before that plan; the exact arrangement at the instant of
    /// planning was not logged.
    func testAMonitorAddedWhileOnDoesNotBecomeTheMainDisplay() {
        let home = Baseline(builtin: panel, others: [lenovo], mainOther: nil)
        let midChange = Baseline(
            builtin: CGRect(x: -1440, y: 1092, width: 1440, height: 932),
            others: [
                DisplayBox(id: 2, frame: CGRect(x: 1892, y: 163, width: 1920, height: 1080)),
                DisplayBox(id: 58, frame: CGRect(x: -1280, y: 0, width: 1280, height: 720)),
            ],
            mainOther: 58
        )
        // What the app did before the fix: it planned from the half-changed
        // arrangement, and the working desktop did not get the origin.
        let wrong = Arrangement.plan(
            builtinOld: midChange.builtin,
            builtinNewSize: CGSize(width: 1440, height: 932),
            others: midChange.others,
            virtualSize: CGSize(width: 1892, height: 1092),
            mainOther: midChange.mainOther
        )
        XCTAssertNotEqual(wrong.virtualFrame.origin, .zero)

        let baseline = Baseline.afterChange(current: midChange, home: home)
        XCTAssertNil(baseline.mainOther)
        XCTAssertEqual(baseline.builtin, panel)
        // The monitor known from before keeps its remembered place.
        XCTAssertEqual(baseline.others.first { $0.id == 2 }, lenovo)

        let plan = Arrangement.plan(
            builtinOld: baseline.builtin,
            builtinNewSize: CGSize(width: 1440, height: 932),
            others: baseline.others,
            virtualSize: CGSize(width: 1892, height: 1092),
            mainOther: baseline.mainOther
        )
        // The working desktop is the main display, at the origin.
        XCTAssertEqual(plan.virtualFrame.origin, .zero)
        // The known monitor sits where it sat on the very first plan.
        XCTAssertEqual(plan.others[2], CGPoint(x: 1892, y: 163))
        // Nothing overlaps anything else.
        var frames = [plan.virtualFrame, CGRect(origin: plan.builtinOrigin, size: CGSize(width: 1440, height: 932))]
        frames.append(CGRect(origin: plan.others[2]!, size: lenovo.frame.size))
        frames.append(CGRect(origin: plan.others[58]!, size: CGSize(width: 1280, height: 720)))
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] {
                XCTAssertFalse(frame.intersection(other).width > 0.5 && frame.intersection(other).height > 0.5, "\(frame) overlaps \(other)")
            }
        }
    }

    func testADisplayNumberReusedByADifferentMonitorIsNotTakenForTheOldOne() {
        let home = Baseline(builtin: panel, others: [lenovo], mainOther: nil)
        // Number 2 again, but a different size: another monitor at another desk.
        let midChange = Baseline(builtin: CGRect(x: -1440, y: 1092, width: 1440, height: 932), others: [DisplayBox(id: 2, frame: CGRect(x: 0, y: 12, width: 2560, height: 1440))], mainOther: nil)
        let baseline = Baseline.afterChange(current: midChange, home: home)
        XCTAssertEqual(baseline.others, [DisplayBox(id: 2, frame: CGRect(x: 1440, y: -1080, width: 2560, height: 1440))])
    }

    func testAnExternalMainDisplayKeepsTheMenuBarAcrossAChange() {
        let home = Baseline(builtin: CGRect(x: -1920, y: 0, width: 1920, height: 1243), others: [DisplayBox(id: 2, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))], mainOther: 2)
        let midChange = Baseline(builtin: CGRect(x: 0, y: 0, width: 1440, height: 932), others: [DisplayBox(id: 2, frame: CGRect(x: 3000, y: 0, width: 1920, height: 1080)), DisplayBox(id: 9, frame: CGRect(x: 1440, y: 0, width: 1280, height: 720))], mainOther: 9)
        XCTAssertEqual(Baseline.afterChange(current: midChange, home: home).mainOther, 2)
    }

    func testWhenTheMainMonitorIsUnpluggedTheWorkingDesktopTakesTheMenuBar() {
        let home = Baseline(builtin: CGRect(x: -1920, y: 0, width: 1920, height: 1243), others: [DisplayBox(id: 2, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))], mainOther: 2)
        let midChange = Baseline(builtin: CGRect(x: 0, y: 0, width: 1440, height: 932), others: [], mainOther: nil)
        let baseline = Baseline.afterChange(current: midChange, home: home)
        XCTAssertNil(baseline.mainOther)
        XCTAssertTrue(baseline.others.isEmpty)
    }

    func testANewMonitorKeepsItsPlaceRelativeToThePanel() {
        let home = Baseline(builtin: panel, others: [], mainOther: nil)
        // The panel is parked; the new monitor sits directly to its right.
        let midChange = Baseline(builtin: CGRect(x: -1440, y: 1092, width: 1440, height: 932), others: [DisplayBox(id: 7, frame: CGRect(x: 0, y: 1092, width: 1280, height: 720))], mainOther: nil)
        let baseline = Baseline.afterChange(current: midChange, home: home)
        XCTAssertEqual(baseline.others, [DisplayBox(id: 7, frame: CGRect(x: 1440, y: 0, width: 1280, height: 720))])
    }

    // MARK: Camera gap

    private let air15 = PixelSize(width: 2880, height: 1864)

    func testTheCameraSpanIsGivenInDesktopPoints() {
        // 15-inch Air: housing 1284...1596 px, working area starts 38 px in, 2842 px shown as 1894 pt.
        let span = CameraGap.span(housing: 1284...1596, stripHeight: 64, panel: air15, margins: Margins(left: 38, bottom: 160), desktopWidth: 1894, cushion: 0)
        XCTAssertEqual(span!.lowerBound, 1246.0 / 1.5005, accuracy: 0.5)
        XCTAssertEqual(span!.upperBound, 1558.0 / 1.5005, accuracy: 0.5)
    }

    func testNoCameraSpanWhenTheWorkingAreaStartsBelowTheCamera() {
        XCTAssertNil(CameraGap.span(housing: 1284...1596, stripHeight: 64, panel: air15, margins: Margins(left: 38, top: 64, bottom: 160), desktopWidth: 1894))
    }

    func testNoCameraSpanWhenTheWorkingAreaLiesBesideTheCamera() {
        XCTAssertNil(CameraGap.span(housing: 1284...1596, stripHeight: 64, panel: air15, margins: Margins(left: 1700), desktopWidth: 780))
    }

    func testNoCameraSpanOnAPanelWithoutACamera() {
        XCTAssertNil(CameraGap.span(housing: 1284...1596, stripHeight: 0, panel: air15, margins: Margins(), desktopWidth: 1920))
    }

    func testACameraHalfInsideTheWorkingAreaIsCutAtItsEdge() {
        let span = CameraGap.span(housing: 1284...1596, stripHeight: 64, panel: air15, margins: Margins(left: 1400), desktopWidth: 740, cushion: 0)
        XCTAssertEqual(span!.lowerBound, 0)
        XCTAssertEqual(span!.upperBound, 196.0 / 2.0, accuracy: 0.5)
    }
}
