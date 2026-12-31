import Testing

@testable import OpenCineCameraVocabulary

@Suite struct KnownReferenceLossTests {
    @Test(arguments: [true, false])
    func explicitLossRequestsTheExistingRepairBeforeTheOrdinaryTimeout(hasFormat: Bool) {
        func snapshot(elapsed: Double = 0) -> FeedWatchdog.Snapshot {
            var result = Self.snapshot(elapsed: elapsed)
            result.hasFormat = hasFormat
            return result
        }
        var dog = FeedWatchdog()
        #expect(dog.tick(snapshot()) == .rebuildVTSession)
        #expect(dog.stage == .rebuildVT)
        #expect(dog.lastActionAt == 100)
        for elapsed in [0.1, 1, 2, 8, 15.999] {
            #expect(dog.tick(snapshot(elapsed: elapsed)) == .none)
            #expect(dog.lastActionAt == 100, "Repeated loss cannot renew the repair deadline")
        }
        #expect(dog.tick(snapshot(elapsed: 16)) == .fullSessionRejoin)
        #expect(dog.tick(snapshot(elapsed: 17)) == .none)
    }

    @Test func clearingLossBeforeNewOutputDoesNotReleaseAnEarlyRepair() {
        var dog = FeedWatchdog()
        #expect(dog.tick(Self.snapshot()) == .rebuildVTSession)
        for elapsed in [0.1, 0.5, 1] {
            var snap = Self.snapshot(elapsed: elapsed)
            snap.referenceRecoveryNeeded = false
            #expect(dog.tick(snap) == .none)
            #expect(dog.stage == .rebuildVT, "The still-young output predates this action")
        }
        var recovered = Self.snapshot(elapsed: 1.1)
        recovered.lastDecoderOutputAge = 0.01
        #expect(dog.tick(recovered) == .none)
        #expect(dog.stage == .rebuildVT, "A late old-GOP output cannot clear explicit loss")
        recovered.referenceRecoveryNeeded = false
        #expect(dog.tick(recovered) == .none)
        #expect(dog.stage == .idle)
    }

    @Test func missingOutputProofCannotCompleteAnEarlyRepair() {
        var dog = FeedWatchdog()
        #expect(dog.tick(Self.snapshot()) == .rebuildVTSession)
        var snap = Self.snapshot(elapsed: 16)
        snap.referenceRecoveryNeeded = false
        snap.lastDecoderOutputAge = nil
        snap.lastDecodedFrameAge = nil
        #expect(dog.tick(snap) == .fullSessionRejoin)
    }

    @Test func noExplicitLossKeepsTheOrdinaryOutputThreshold() {
        var dog = FeedWatchdog()
        var snap = Self.snapshot()
        snap.referenceRecoveryNeeded = false
        snap.lastDecoderOutputAge = 1.999
        #expect(dog.tick(snap) == .none)
        snap.lastDecoderOutputAge = 2
        #expect(dog.tick(snap) == .rebuildVTSession)
    }

    @Test func referenceLossPreservesReadinessAndEveryControlGrace() {
        for gate in 0..<10 {
            var dog = FeedWatchdog()
            var snap = Self.snapshot()
            switch gate {
            case 0: snap.repairReady = false
            case 1: snap.pathReady = false
            case 2: snap.zoomPinchActive = true
            case 3: snap.gimbalStickHeld = true
            case 4: snap.secondsSinceCameraSet = 0.1
            case 5: snap.secondsSinceFocusTrackSet = 0.1
            case 6: snap.secondsSinceZoomSet = 0.1
            case 7: snap.secondsSinceGimbalThrow = 0.1
            case 8: snap.secondsSinceLastEnable = 1
            default: snap.live = false
            }
            #expect(dog.tick(snap) == .none)
            #expect(dog.stage == .idle, "A blocked request spends no repair action")
            #expect(dog.tick(Self.snapshot(elapsed: 0.1)) == .rebuildVTSession)
        }
    }

    @Test func startupAndUnobservableOutputCannotFastRepair() {
        for gate in 0..<2 {
            var snap = Self.snapshot()
            switch gate {
            case 0: snap.sawPicture = false
            default: snap.decoderOutputExpected = false
            }
            var dog = FeedWatchdog()
            #expect(dog.tick(snap) == .none)
        }
        var healthy = Self.snapshot()
        healthy.referenceRecoveryNeeded = false
        healthy.lastDecodedFrameAge = 20
        healthy.lastDecoderOutputAge = 0.01
        var dog = FeedWatchdog()
        #expect(dog.tick(healthy) == .none, "A presentation-only stall still owns no codec repair")
    }

    @Test func rejoinOwnerRetriesALossRepairOnlyAfterCooldown() {
        var dog = FeedWatchdog()
        #expect(dog.tick(Self.snapshot()) == .rebuildVTSession)
        #expect(dog.tick(Self.snapshot(elapsed: 16)) == .fullSessionRejoin)
        // Android 0.1.5+90: packets came back after the rejoin with the
        // references still lost, and the picture sat stale for 21 to 74 s.
        for elapsed in [16.5, 20, 30.9] {
            #expect(dog.tick(Self.snapshot(elapsed: elapsed)) == .none)
            #expect(dog.stage == .fullRejoin, "Continuous packets cannot restart the budget")
        }
        #expect(dog.tick(Self.snapshot(elapsed: 31)) == .rebuildVTSession)
    }

    @Test func lossAfterAnAnsweredEnableSkipsTheGOPHold() {
        var snap = Self.snapshot()
        snap.secondsSinceLastEnable = 1
        var dog = FeedWatchdog()
        #expect(dog.tick(snap) == .none, "The enable is still waiting for its IRAP")
        snap.secondsSinceLastIrap = 1.5
        #expect(dog.tick(snap) == .none, "An IRAP from before the enable did not answer it")
        // 19 of 21 iOS freshInputStaleOutput: one lost AU right after the
        // requested IRAP landed, then an 8 s freeze behind that enable's hold.
        snap.secondsSinceLastIrap = 0.5
        #expect(dog.tick(snap) == .rebuildVTSession)
    }

    /// A lost packet needs a keyframe, not a new decoder: the shell that asks for one first keeps
    /// its decoder, and an unanswered request still ends in the decoder repair.
    @Test func aLossAsksForAKeyframeBeforeTheDecoderRepair() {
        var dog = FeedWatchdog()
        #expect(dog.tick(Self.keyframeFirst()) == .requestKeyframe)
        #expect(!dog.isRecovering, "The last picture stays up while the keyframe is on its way")
        for elapsed in [0.1, 1, 1.9] {
            #expect(dog.tick(Self.keyframeFirst(elapsed: elapsed, enableAge: elapsed)) == .none)
        }
        #expect(dog.tick(Self.keyframeFirst(elapsed: 2, enableAge: 2)) == .rebuildVTSession)
        #expect(dog.tick(Self.keyframeFirst(elapsed: 17.9, enableAge: 15.9)) == .none)
        #expect(dog.tick(Self.keyframeFirst(elapsed: 18, enableAge: 16)) == .fullSessionRejoin)
    }

    @Test func anAnsweredKeyframeRequestReturnsToIdle() {
        var dog = FeedWatchdog()
        #expect(dog.tick(Self.keyframeFirst()) == .requestKeyframe)
        var restored = Self.keyframeFirst(elapsed: 0.4, enableAge: 0.4)
        restored.referenceRecoveryNeeded = false
        restored.secondsSinceLastIrap = 0.1
        #expect(dog.tick(restored) == .none)
        #expect(dog.stage == .idle)
    }

    @Test func lossesInARowAskForOneKeyframeASecond() {
        var dog = FeedWatchdog()
        #expect(dog.tick(Self.keyframeFirst()) == .requestKeyframe)
        // The keyframe landed 0.3 s after the request, and the next packet was lost.
        #expect(dog.tick(Self.keyframeFirst(elapsed: 0.5, enableAge: 0.5, irapAge: 0.2)) == .none)
        #expect(
            dog.tick(Self.keyframeFirst(elapsed: 1, enableAge: 1, irapAge: 0.7))
                == .requestKeyframe)
    }

    @Test func aBrokenOrSilentDecoderStillGetsItsRepairAtOnce() {
        var failed = Self.keyframeFirst()
        failed.decoderFailed = true
        var dog = FeedWatchdog()
        #expect(dog.tick(failed) == .rebuildVTSession)
        var silent = Self.keyframeFirst()
        silent.lastDecoderOutputAge = 2
        dog = FeedWatchdog()
        #expect(dog.tick(silent) == .rebuildVTSession)
    }

    @Test func aKeyframeRequestKeepsEveryGrace() {
        for gate in 0..<9 {
            var dog = FeedWatchdog()
            var snap = Self.keyframeFirst()
            switch gate {
            case 0: snap.repairReady = false
            case 1: snap.pathReady = false
            case 2: snap.zoomPinchActive = true
            case 3: snap.gimbalStickHeld = true
            case 4: snap.secondsSinceCameraSet = 0.1
            case 5: snap.secondsSinceFocusTrackSet = 0.1
            case 6: snap.secondsSinceZoomSet = 0.1
            case 7: snap.secondsSinceGimbalThrow = 0.1
            default: snap.secondsSinceLastEnable = 1
            }
            #expect(dog.tick(snap) == .none)
            #expect(dog.stage == .idle)
        }
    }

    /// Field 1f04a311 (PI-2E): -12903 with referenceRecoveryNeeded, yet the
    /// watchdog stayed idle for 33 s. Incidents must say which gate held it.
    @Test func everyQuietTickNamesTheGateThatHeldTheLadder() {
        var dog = FeedWatchdog()
        #expect(dog.lastHold == nil)
        var snap = Self.snapshot()
        snap.live = false
        #expect(dog.tick(snap) == .none && dog.lastHold == .notLive)
        snap = Self.snapshot()
        snap.pathReady = false
        #expect(dog.tick(snap) == .none && dog.lastHold == .pathNotReady)
        snap = Self.snapshot()
        snap.repairReady = false
        #expect(dog.tick(snap) == .none && dog.lastHold == .repairNotReady)
        snap = Self.snapshot()
        snap.decoderOutputExpected = false
        #expect(dog.tick(snap) == .none && dog.lastHold == .outputNotExpected)
        snap.referenceRecoveryNeeded = false
        #expect(dog.tick(snap) == .none && dog.lastHold == .receiveAlive)
        #expect(dog.tick(Self.snapshot()) == .rebuildVTSession && dog.lastHold == .fired)
        #expect(dog.tick(Self.snapshot(elapsed: 1)) == .none && dog.lastHold == .repairDeadline)
        #expect(dog.stage == .rebuildVT, "Recording the gate does not move the ladder")
    }

    private static func keyframeFirst(
        elapsed: Double = 0, enableAge: Double = 60, irapAge: Double? = nil
    ) -> FeedWatchdog.Snapshot {
        var snap = snapshot(elapsed: elapsed)
        snap.keyframeFirst = true
        snap.secondsSinceLastEnable = enableAge
        snap.secondsSinceLastIrap = irapAge ?? 59 + elapsed
        return snap
    }

    private static func snapshot(elapsed: Double = 0) -> FeedWatchdog.Snapshot {
        FeedWatchdog.Snapshot(
            now: 100 + elapsed,
            lastDecodedFrameAge: 0.239 + elapsed,
            lastVideoPacketAge: 0.01, lastAccessUnitAge: 0.01, lastStatusAge: 0.01,
            flowHealthy: true, pathReady: true, hasFormat: true, decoderFailed: false,
            live: true, sawPicture: true,
            lastDecoderOutputAge: 0.239 + elapsed, decoderOutputExpected: true,
            referenceRecoveryNeeded: true)
    }
}
