import Foundation
import Testing

@testable import OpenCineNikon

/// A focus pull between AF points (PULL / SEQ): the marks, the route each focus mode allows, and
/// the run that moves the AF point, waits for the body's AF to land and holds.
@Suite struct NikonFocusPullTests {
    // MARK: - Marks

    @Test func marksKeepTheNewestSixAndTakeTheNewHold() {
        var plan = NikonFocusPullPlan()
        #expect(plan.newHold == 2)
        plan.setNewHold(5)
        for index in 0..<7 { plan.add(x: Double(index) / 10, y: 0.5) }
        #expect(plan.points.count == NikonFocusPullPlan.maxPoints)
        // The seventh drops the oldest: the first mark left is the second one added.
        #expect(plan.points.first?.x == 0.1)
        #expect(plan.points.last?.x == 0.6)
        #expect(plan.points.allSatisfy { $0.hold == 5 })
    }

    @Test func marksClampToThePictureAndMoveAndRetimeByIdentity() {
        var plan = NikonFocusPullPlan()
        let first = plan.add(x: -0.2, y: 1.4)
        let second = plan.add(x: 0.7, y: 0.3)
        #expect(first.x == 0 && first.y == 1)
        #expect(first.id != second.id)
        plan.move(second.id, x: 0.25, y: 2)
        #expect(plan.points[1].x == 0.25 && plan.points[1].y == 1)
        plan.setHold(8, for: first.id)
        #expect(plan.points[0].hold == 8)
        // Only the ladder's holds are accepted.
        plan.setHold(4, for: first.id)
        plan.setNewHold(0.25)
        #expect(plan.points[0].hold == 8)
        #expect(plan.newHold == 2)
        plan.remove(first.id)
        #expect(plan.points.map(\.id) == [second.id])
        plan.removeAll()
        #expect(plan.points.isEmpty)
    }

    @Test func holdLadderAndLabelsRoundTrip() {
        #expect(NikonFocusPullPlan.holdOptions == [0.5, 1, 2, 3, 5, 8])
        #expect(NikonFocusPullPlan.holdOptions.map(NikonFocusPullPlan.holdLabel) == [
            "0.5 s", "1 s", "2 s", "3 s", "5 s", "8 s",
        ])
        for hold in NikonFocusPullPlan.holdOptions {
            #expect(NikonFocusPullPlan.hold(label: NikonFocusPullPlan.holdLabel(hold)) == hold)
        }
        #expect(NikonFocusPullPlan.hold(label: "4 s") == nil)
    }

    // MARK: - Route

    @Test func eachFocusModeGetsTheRouteTheBodyCanRun() {
        // Video AF-C and AF-F chase the point themselves; AF-S switches to AF-F for the pull.
        #expect(NikonFocusPullRoute.resolve(focusMode: "AF-C", photography: false) == .continuous(restoresAFS: false))
        #expect(NikonFocusPullRoute.resolve(focusMode: "AF-F", photography: false) == .continuous(restoresAFS: false))
        #expect(NikonFocusPullRoute.resolve(focusMode: "AF-S", photography: false) == .continuous(restoresAFS: true))
        // Stills live view runs no continuous AF without a half-press, so every mark drives once.
        #expect(NikonFocusPullRoute.resolve(focusMode: "AF-S", photography: true) == .drivePerPoint)
        #expect(NikonFocusPullRoute.resolve(focusMode: "AF-C", photography: true) == .drivePerPoint)
        // MF or an unread mode cannot pull.
        #expect(!NikonFocusPullRoute.resolve(focusMode: "MF", photography: false).canRun)
        #expect(!NikonFocusPullRoute.resolve(focusMode: nil, photography: false).canRun)
        #expect(!NikonFocusPullRoute.resolve(focusMode: "", photography: true).canRun)
    }

    // MARK: - Run

    private func plan(_ count: Int, hold: Double = 2) -> NikonFocusPullPlan {
        var plan = NikonFocusPullPlan()
        plan.setNewHold(hold)
        for index in 0..<count { plan.add(x: Double(index + 1) / 5, y: 0.5) }
        return plan
    }

    @Test func nothingRunsWithoutMarksOrAnAFMode() {
        #expect(NikonFocusPullRun(plan: NikonFocusPullPlan(), route: .drivePerPoint, mode: .sequence) == nil)
        #expect(NikonFocusPullRun(plan: plan(2), route: .unavailable("MF"), mode: .sequence) == nil)
    }

    @Test func sequenceFromAFSSwitchesToAFFLandsEachMarkHoldsAndRestores() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(2, hold: 1), route: .continuous(restoresAFS: true), mode: .sequence))
        #expect(run.next(now: 0, focusMode: "AF-S") == .setFocusMode("AF-F"))
        // Nothing new is sent while a command is out.
        #expect(run.next(now: 0.01, focusMode: "AF-S") == .wait)
        run.handle(.commandSucceeded, now: 0.05)
        #expect(run.next(now: 0.05, focusMode: "AF-F") == .moveArea(index: 0, x: 0.2, y: 0.5, drive: false))
        run.handle(.commandSucceeded, now: 0.1)
        #expect(run.status == .landing(0))
        // The hold starts when the header says AF stopped driving, not on a timer.
        run.handle(.frame(driving: true), now: 0.2)
        run.handle(.frame(driving: true), now: 0.6)
        #expect(run.status == .landing(0))
        run.handle(.frame(driving: false), now: 0.9)
        #expect(run.status == .holding(0))
        #expect(run.next(now: 1.5, focusMode: "AF-F") == .wait)
        #expect(run.next(now: 1.9, focusMode: "AF-F") == .moveArea(index: 1, x: 0.4, y: 0.5, drive: false))
        run.handle(.commandSucceeded, now: 2.0)
        run.handle(.frame(driving: true), now: 2.1)
        run.handle(.frame(driving: false), now: 2.4)
        // The last mark ends the pull: no hold, AF-S comes back while the body still reads AF-F.
        #expect(run.status == .restoring)
        #expect(run.next(now: 2.4, focusMode: "AF-F") == .restoreFocusMode("AF-S"))
        run.handle(.commandSucceeded, now: 2.5)
        #expect(run.status == .finished(.completed))
        #expect(run.next(now: 2.6, focusMode: "AF-S") == .finished(.completed))
    }

    @Test func restoreIsSkippedWhenTheOperatorChangedTheModeDuringThePull() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(1), route: .continuous(restoresAFS: true), mode: .sequence))
        _ = run.next(now: 0, focusMode: "AF-S")
        run.handle(.commandSucceeded, now: 0)
        _ = run.next(now: 0, focusMode: "AF-F")
        run.handle(.commandSucceeded, now: 0)
        run.handle(.frame(driving: true), now: 0.1)
        run.handle(.frame(driving: false), now: 0.3)
        #expect(run.next(now: 0.3, focusMode: "AF-C") == .finished(.completed))
    }

    @Test func aMarkAlreadyInFocusLandsAfterAQuietSpellAndAStalledFeedAfterTheTimeout() throws {
        var quiet = try #require(NikonFocusPullRun(plan: plan(2), route: .continuous(restoresAFS: false), mode: .sequence))
        #expect(quiet.next(now: 0, focusMode: "AF-C") == .moveArea(index: 0, x: 0.2, y: 0.5, drive: false))
        quiet.handle(.commandSucceeded, now: 0)
        quiet.handle(.frame(driving: false), now: 0.1)
        #expect(quiet.status == .landing(0))
        quiet.handle(.frame(driving: nil), now: NikonFocusPullRun.quietLanding)
        #expect(quiet.status == .holding(0))

        var stalled = try #require(NikonFocusPullRun(plan: plan(2), route: .continuous(restoresAFS: false), mode: .sequence))
        _ = stalled.next(now: 0, focusMode: "AF-C")
        stalled.handle(.commandSucceeded, now: 0)
        stalled.handle(.frame(driving: true), now: 0.1)
        #expect(stalled.next(now: NikonFocusPullRun.landingTimeout - 0.1, focusMode: "AF-C") == .wait)
        #expect(stalled.status == .landing(0))
        _ = stalled.next(now: NikonFocusPullRun.landingTimeout, focusMode: "AF-C")
        #expect(stalled.status == .holding(0))
    }

    @Test func drivePerPointLandsOnTheAFAnswerAndRemembersAMiss() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(3, hold: 0.5), route: .drivePerPoint, mode: .sequence))
        #expect(run.next(now: 0, focusMode: "AF-S") == .moveArea(index: 0, x: 0.2, y: 0.5, drive: true))
        run.handle(.afResult(landed: false), now: 0.4)
        #expect(run.status == .holding(0))
        #expect(run.missed == [0])
        #expect(run.next(now: 0.9, focusMode: "AF-S") == .moveArea(index: 1, x: 0.4, y: 0.5, drive: true))
        run.handle(.commandSucceeded, now: 1.0)
        #expect(run.status == .holding(1))
        // Next skips the rest of a hold.
        run.handle(.nextMark, now: 1.1)
        #expect(run.next(now: 1.1, focusMode: "AF-S") == .moveArea(index: 2, x: 0.6, y: 0.5, drive: true))
        run.handle(.afResult(landed: true), now: 1.3)
        #expect(run.next(now: 1.3, focusMode: "AF-S") == .finished(.completed))
        #expect(run.missed == [0])
    }

    @Test func pullStepsOneMarkPerPress() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(2, hold: 8), route: .continuous(restoresAFS: false), mode: .pull))
        #expect(run.next(now: 0, focusMode: "AF-F") == .moveArea(index: 0, x: 0.2, y: 0.5, drive: false))
        run.handle(.commandSucceeded, now: 0)
        run.handle(.frame(driving: true), now: 0.1)
        run.handle(.frame(driving: false), now: 0.2)
        #expect(run.status == .waitingForNext(0))
        // The hold does not move a PULL on; only the operator does.
        #expect(run.next(now: 30, focusMode: "AF-F") == .wait)
        run.handle(.nextMark, now: 31)
        #expect(run.next(now: 31, focusMode: "AF-F") == .moveArea(index: 1, x: 0.4, y: 0.5, drive: false))
    }

    @Test func cancelWaitsForTheCommandInFlightThenRestores() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(3), route: .continuous(restoresAFS: true), mode: .sequence))
        _ = run.next(now: 0, focusMode: "AF-S")
        run.handle(.commandSucceeded, now: 0)
        _ = run.next(now: 0, focusMode: "AF-F")
        run.handle(.cancel, now: 0.05)
        #expect(run.next(now: 0.05, focusMode: "AF-F") == .wait)
        run.handle(.commandSucceeded, now: 0.1)
        #expect(run.next(now: 0.1, focusMode: "AF-F") == .restoreFocusMode("AF-S"))
        run.handle(.commandSucceeded, now: 0.2)
        #expect(run.status == .finished(.cancelled))
    }

    @Test func aRefusedCommandEndsThePullAndStillRestores() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(2), route: .continuous(restoresAFS: true), mode: .sequence))
        _ = run.next(now: 0, focusMode: "AF-S")
        run.handle(.commandSucceeded, now: 0)
        _ = run.next(now: 0, focusMode: "AF-F")
        run.handle(.commandFailed("Device busy"), now: 0.1)
        #expect(run.next(now: 0.1, focusMode: "AF-F") == .restoreFocusMode("AF-S"))
        run.handle(.commandFailed("Access denied"), now: 0.2)
        #expect(run.status == .finished(.failed("Device busy")))
        // A failed switch never changed the mode, so nothing is restored.
        var refused = try #require(NikonFocusPullRun(plan: plan(2), route: .continuous(restoresAFS: true), mode: .sequence))
        _ = refused.next(now: 0, focusMode: "AF-S")
        refused.handle(.commandFailed("Access denied"), now: 0.1)
        #expect(refused.next(now: 0.1, focusMode: "AF-S") == .finished(.failed("Access denied")))
    }

    @Test func theActiveMarkFollowsTheRun() throws {
        var run = try #require(NikonFocusPullRun(plan: plan(2), route: .continuous(restoresAFS: false), mode: .sequence))
        #expect(run.activeIndex == nil)
        _ = run.next(now: 0, focusMode: "AF-C")
        #expect(run.activeIndex == 0)
        #expect(run.isRunning)
        run.handle(.cancel, now: 0.1)
        run.handle(.commandSucceeded, now: 0.1)
        _ = run.next(now: 0.1, focusMode: "AF-C")
        #expect(!run.isRunning)
    }

    // MARK: - Header

    @Test func headerByte41ReportsWhetherAFIsDriving() {
        func header(driving: UInt8?) -> Data {
            var bytes = [UInt8](repeating: 0, count: 64)
            bytes[16] = 0x17; bytes[17] = 0xA0  // 6048
            bytes[18] = 0x0D; bytes[19] = 0x48  // 3400
            if let driving { bytes[41] = driving }
            bytes[44] = 1
            bytes[48] = 0; bytes[49] = 100; bytes[50] = 0; bytes[51] = 100
            bytes[52] = 0x0B; bytes[53] = 0xD0; bytes[54] = 0x06; bytes[55] = 0xA4
            return Data(bytes)
        }
        #expect(PTPLiveViewObject.focusInfo(from: header(driving: 1))?.focusDriving == true)
        #expect(PTPLiveViewObject.focusInfo(from: header(driving: 0))?.focusDriving == false)
        #expect(PTPLiveViewObject.focusInfo(from: header(driving: 7))?.focusDriving == nil)
    }
}
