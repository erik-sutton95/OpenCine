import Foundation
import OpenCineCore
import Testing

@testable import OpenCineDJI

struct MulticamTests {
    @Test func stationFallbackRequiresExplicitMissingQueryAndAcceptedSetter() {
        #expect(MulticamStationPolicy.decision(reply: [0xe0], allowMissingQuery: false) == .reject)
        #expect(
            MulticamStationPolicy.decision(reply: [0xe0], allowMissingQuery: true)
                == .setWithoutReadback)
        #expect(
            MulticamStationPolicy.decision(reply: [0, 0], allowMissingQuery: true) == .setAndVerify)
        #expect(
            MulticamStationPolicy.decision(reply: [0, 1], allowMissingQuery: true)
                == .alreadyStation)
        let rejected: [[UInt8]] = [
            [], [0], [0xff], [1, 0xff], [0xe0, 0], [1, 8], [0, 8, 0], [0, 0, 0],
        ]
        for reply in rejected {
            #expect(
                MulticamStationPolicy.decision(reply: reply, allowMissingQuery: true) == .reject)
        }
        #expect(MulticamStationPolicy.acceptsSetter([0], missingQuery: true))
        #expect(!MulticamStationPolicy.acceptsSetter([0], missingQuery: false))
        #expect(MulticamStationPolicy.acceptsSetter([0, 0], missingQuery: false))
        for reply: [UInt8] in [[], [0xe0], [0, 0, 0], [0, 1]] {
            #expect(!MulticamStationPolicy.acceptsSetter(reply, missingQuery: true))
        }
    }

    /// Pocket 4 Pro answered the role getter with `00 08` on 2026-11-21. An unrecognized
    /// two-byte `00 xx` role tries the STA switch once, like AP, and still needs the readback.
    @Test func unrecognizedTwoByteRoleTriesTheStationSwitch() {
        for allowMissingQuery in [false, true] {
            #expect(
                MulticamStationPolicy.decision(reply: [0, 8], allowMissingQuery: allowMissingQuery)
                    == .setAndVerify)
            #expect(
                MulticamStationPolicy.decision(reply: [0, 0], allowMissingQuery: allowMissingQuery)
                    == .setAndVerify)
            #expect(
                MulticamStationPolicy.decision(reply: [0, 1], allowMissingQuery: allowMissingQuery)
                    == .alreadyStation)
        }
    }

    @Test func stationRoleIsIndependentOfShootingMode() {
        let station = MulticamCommands.stationMode(true, seq: 42)
        #expect(station.receiver == 7)
        #expect(station.cmdSet == 7 && station.cmdId == 0x48)
        #expect(station.payload == [1])
        #expect(station.flags == 0x40 && station.seq == 42)
        #expect(MulticamCommands.stationMode(false, seq: 43).payload == [0])
        let getter = MulticamCommands.wifiWorkMode(seq: 44)
        #expect(getter.cmdSet == 7 && getter.cmdId == 0x39 && getter.payload == [0])
        let video = MulticamCommands.videoMode(seq: 45)
        #expect(video.receiver == 8 && video.cmdSet == 2 && video.cmdId == 0xe1)
        #expect(video.payload == [1])
        #expect(DumlTransport.scanFrames(Duml.encode(station)) == [station])
    }

    @Test func recordingControlWaitsForInitialWindowRatherThanHandshakeReply() {
        var handshake = [UInt8](repeating: 0, count: 15)
        handshake[8] = 1
        #expect(MulticamCommands.controlSequence(fromInitialWindow: handshake) == nil)
        var window = [UInt8](repeating: 0, count: 34)
        window[6] = 1
        window[8] = 0x38
        window[9] = 0x12
        #expect(MulticamCommands.controlSequence(fromInitialWindow: window) == 0x1240)
        window[6] = 3
        #expect(MulticamCommands.controlSequence(fromInitialWindow: window) == nil)
    }

    /// Both observed success shapes connect; only the Wi-Fi transition `01 ff`
    /// retries, and only within the attempt budget.
    @Test func joinPolicyAcceptsObservedSuccessAndRetriesOnlyTheTransition() {
        #expect(MulticamJoinPolicy.decision(reply: [0, 0, 0], attempt: 1) == .connected)
        #expect(MulticamJoinPolicy.decision(reply: [0, 0, 1], attempt: 1) == .rejected)
        #expect(MulticamJoinPolicy.decision(reply: [0, 0, 0, 0], attempt: 1) == .rejected)
        #expect(MulticamJoinPolicy.decision(reply: [1, 0xff], attempt: 1) == .retry)
        #expect(MulticamJoinPolicy.decision(reply: [0, 0], attempt: 2) == .connected)
        #expect(MulticamJoinPolicy.decision(reply: [1, 0xff], attempt: 3) == .rejected)
        #expect(MulticamJoinPolicy.decision(reply: [1, 1], attempt: 1) == .rejected)
        #expect(MulticamJoinPolicy.decision(reply: [], attempt: 1) == .rejected)
        #expect(MulticamJoinPolicy.decision(reply: [0], attempt: 1) == .rejected)
    }

    @Test func joinUsesUTF8LengthsAndRejectsOversizedSSID() throws {
        let command = try MulticamCommands.join(ssid: "Café", password: "", seq: 1)
        #expect(command.payload == [5] + Array("Café".utf8) + [0])
        #expect(throws: MulticamCommands.Failure.self) {
            try MulticamCommands.join(ssid: String(repeating: "a", count: 33), password: "", seq: 1)
        }
    }
}

struct MulticamSupportTests {
    @Test func qualificationPreservesCapturedPreviewAndExperimentalPolicy() {
        #expect(MulticamSupport.qualification(nil) == .unknown)
        #expect(MulticamSupport.qualification(nil, experimental: true) == .unknown)
        let captured = CameraModel.resolve(modelId: 0x20, name: "Osmo Pocket 3")
        #expect(MulticamSupport.qualification(captured) == .qualified)
        let experimental = CameraModel.resolve(modelId: 0x14, name: "Osmo Action 4")
        #expect(MulticamSupport.qualification(experimental) == .refused(.unsupportedConfiguration))
        #expect(MulticamSupport.qualification(experimental, experimental: true) == .qualified)
        let unlisted = CameraModel.resolve(modelId: 0x7e, name: "DJI Neo")
        #expect(
            MulticamSupport.qualification(unlisted, experimental: true)
                == .refused(.unsupportedConfiguration))
    }
    @Test func previewIsLimitedToCapturedLiveEnableBodies() {
        for (id, name) in [
            (0x20, "Osmo Pocket 3"), (0x21, "Osmo Pocket 4"), (0x22, "Osmo Pocket 4 Pro"),
            (0x19, "Osmo Nano"),
        ] {
            let model = CameraModel.resolve(modelId: id, name: name)
            #expect(MulticamSupport.appears(model), "\(name)")
            #expect(MulticamSupport.hasPreview(model), "\(name)")
        }
        for (id, name) in [
            (0x10, "Osmo Action 2"), (0x12, "Osmo Action 3"), (0x14, "Osmo Action 4"),
            (0x15, "Osmo Action 5 Pro"), (0x17, "Osmo 360"), (0x18, "Osmo Action 6"),
        ] {
            let model = CameraModel.resolve(modelId: id, name: name)
            #expect(MulticamSupport.appears(model), "\(name)")
            #expect(!MulticamSupport.hasPreview(model), "\(name)")
        }
        let drone = CameraModel.resolve(modelId: 0x7E, name: "DJI Neo")
        #expect(!MulticamSupport.appears(drone))
        #expect(!MulticamSupport.hasPreview(drone))
        #expect(MulticamSupport.hasPreview(.resolve(modelId: nil, name: "OsmoPocket3-Test")))
        let oldPocket = CameraModel.resolve(modelId: nil, name: "Osmo Pocket 2")
        #expect(MulticamSupport.appears(oldPocket))
        #expect(!MulticamSupport.hasPreview(oldPocket))
    }

    @Test func missingRoleQueryOnlyForPocket3AndNanoE0() {
        for (name, accepted) in [
            ("OsmoPocket3-Test", true), ("OsmoNano-Test", true),
            ("OsmoPocket4P-Test", false), ("OsmoAction4-Test", false),
        ] {
            let model = CameraModel.resolve(modelId: nil, name: name)
            #expect(MulticamSupport.acceptsMissingRoleQuery(model, reply: [0xe0]) == accepted)
            for reply: [UInt8] in [[], [0], [0xff], [0xe0, 0], [0, 0]] {
                #expect(!MulticamSupport.acceptsMissingRoleQuery(model, reply: reply))
            }
        }
    }

    @Test func recoveryAllowsTwoRejoinsThenFails() {
        var recovery = MultiviewRecovery()
        let budget = (0..<3).map { _ in recovery.beginRejoin() }
        #expect(budget == [true, true, false])
        #expect(recovery.rejoins == 2)
        #expect(recovery.failed)
        let stalled = FeedWatchdog.Snapshot(
            now: 100, lastDecodedFrameAge: 20, lastVideoPacketAge: 20,
            lastStatusAge: 20, flowHealthy: false, pathReady: true, hasFormat: true,
            decoderFailed: false, live: true, sawPicture: true,
            secondsSinceLastEnable: 50)
        let action = recovery.action(stalled)
        #expect(action == .none)
    }

    /// Scripted camera for the shared station sequence: replies keyed by opcode, in order.
    @MainActor final class StationScript {
        var replies: [UInt8: [[UInt8]]]
        var sent: [UInt8] = []
        var seq: UInt16 = 0
        init(_ replies: [UInt8: [[UInt8]]]) { self.replies = replies }
        func exchange(_ frame: Duml.Frame, _: TimeInterval) throws -> Duml.Frame {
            sent.append(frame.cmdId)
            guard var queue = replies[frame.cmdId], !queue.isEmpty else {
                throw MulticamCommands.Failure.invalidInput  // lost reply
            }
            let payload = queue.removeFirst()
            replies[frame.cmdId] = queue
            return Duml.Frame(
                sender: 7, receiver: 2, seq: frame.seq, flags: 0x80, cmdSet: frame.cmdSet,
                cmdId: frame.cmdId, payload: payload)
        }
    }

    private func pocket4() -> CameraModel { .resolve(modelId: 0x22, name: "OsmoPocket4P-AAAA") }

    @MainActor @Test func stationJoinSetsRoleThenRetriesTransientJoin() async throws {
        let camera = StationScript([
            0x39: [[0, 0], [0, 1]], 0x48: [[0, 0]], 0x47: [[1, 0xff], [0, 0]],
        ])
        var probes = 0
        let outcome = try await StationJoin(
            model: pocket4(), ssid: "Rig Phone", password: "secret", hotspot: true
        ).run(
            identity: [0, 4, 0x41, 0x42], exchange: camera.exchange,
            send: { camera.sent.append($0.cmdId) },
            next: {
                camera.seq += 1
                return camera.seq
            }, status: { _ in }, hotspotReady: { true },
            verifyOnNetwork: {
                probes += 1
                return true
            }, sleep: { _ in })
        #expect(outcome == .joined)
        #expect(camera.sent == [0xe1, 0x39, 0x48, 0x39, 0x47, 0x47])
        #expect(probes == 0)
    }

    @MainActor @Test func stationJoinSwitchesAnUnrecognizedRoleAndWaitsForStation() async throws {
        let camera = StationScript([
            0x39: [[0, 8], [0, 8], [0, 1]], 0x48: [[0, 0]], 0x47: [[0, 0]],
        ])
        var lines: [String] = []
        let outcome = try await StationJoin(
            model: pocket4(), ssid: "Rig Phone", password: "secret", hotspot: false
        ).run(
            identity: [0, 4, 0x41, 0x42], exchange: camera.exchange,
            send: { camera.sent.append($0.cmdId) }, next: { 1 }, status: { _ in },
            hotspotReady: { false }, verifyOnNetwork: { false }, log: { lines.append($0) },
            sleep: { _ in })
        #expect(outcome == .joined)
        #expect(camera.sent == [0xe1, 0x39, 0x48, 0x39, 0x39, 0x47])
        #expect(lines.contains { $0.contains("00 08") && $0.contains("unrecognized") })
    }

    @MainActor @Test func stationJoinFailsWhenAnUnrecognizedRoleNeverReachesStation() async {
        let stuck = StationScript([0x39: Array(repeating: [0, 8], count: 7), 0x48: [[0, 0]]])
        await #expect(throws: StationJoin.Failure.roleStarting) {
            _ = try await StationJoin(
                model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: false
            ).run(
                identity: [0, 4, 0x41, 0x42], exchange: stuck.exchange, send: { _ in },
                next: { 1 }, status: { _ in }, hotspotReady: { false },
                verifyOnNetwork: { false }, sleep: { _ in })
        }
        #expect(!stuck.sent.contains(0x47))
        // Any other readback is not a transition toward station role.
        let drifted = StationScript([0x39: [[0, 8], [0, 2]], 0x48: [[0, 0]]])
        await #expect(throws: StationJoin.Failure.rejected) {
            _ = try await StationJoin(
                model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: false
            ).run(
                identity: [0, 4, 0x41, 0x42], exchange: drifted.exchange, send: { _ in },
                next: { 1 }, status: { _ in }, hotspotReady: { false },
                verifyOnNetwork: { false }, sleep: { _ in })
        }
    }

    @MainActor @Test func stationJoinProbesExistingStationOnlyWhenAsked() async throws {
        let camera = StationScript([0x39: [[0, 1]], 0x47: [[0, 0]]])
        var join = StationJoin(model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: true)
        join.probeExistingStation = true
        let outcome = try await join.run(
            identity: [0, 4, 0x41, 0x42], exchange: camera.exchange, send: { _ in },
            next: { 1 }, status: { _ in }, hotspotReady: { true },
            verifyOnNetwork: { true }, sleep: { _ in })
        #expect(outcome == .verified)
        #expect(camera.sent == [0x39])
    }

    @MainActor @Test func stationProbeMissFallsBackToJoin() async throws {
        struct NotFound: Error {}
        let camera = StationScript([0x39: [[0, 1]], 0x47: [[0, 0]]])
        var join = StationJoin(model: pocket4(), ssid: "Rig", password: "p", hotspot: false)
        join.probeExistingStation = true
        let result = try await join.run(
            identity: [0, 4, 0x41, 0x42], exchange: camera.exchange, send: { _ in },
            next: { 1 }, status: { _ in }, hotspotReady: { false },
            verifyOnNetwork: { throw NotFound() }, sleep: { _ in })
        #expect(result == .joined)
        #expect(camera.sent == [0x39, 0x47])
    }

    @MainActor @Test func stationProbeDoesNotRejoinAfterCancellationOrDuplicate() async {
        struct Duplicate: Error {}
        for cancel in [true, false] {
            let camera = StationScript([0x39: [[0, 1]]])
            var join = StationJoin(model: pocket4(), ssid: "Rig", password: "p", hotspot: false)
            join.probeExistingStation = true
            do {
                _ = try await join.run(
                    identity: [0, 4, 0x41, 0x42], exchange: camera.exchange, send: { _ in },
                    next: { 1 }, status: { _ in }, hotspotReady: { false },
                    verifyOnNetwork: {
                        if cancel { throw CancellationError() }
                        throw StationVerifyFinal(Duplicate())
                    }, sleep: { _ in })
                Issue.record("Expected the probe to stop setup")
            } catch {
                #expect(cancel ? error is CancellationError : error is StationVerifyFinal)
            }
            #expect(camera.sent == [0x39])
        }
    }

    @MainActor @Test func stationJoinChecksLanWhenJoinReplyIsLostAndRejectsBadCredentials()
        async throws
    {
        let lost = StationScript([0x39: [[0, 1]]])
        let found = try await StationJoin(
            model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: false
        ).run(
            identity: [0, 4, 0x41, 0x42], exchange: lost.exchange, send: { _ in }, next: { 1 },
            status: { _ in }, hotspotReady: { false }, verifyOnNetwork: { true }, sleep: { _ in })
        #expect(found == .verified)

        let refused = StationScript([0x39: [[0, 1]], 0x47: [[1, 0xff], [1, 0xff], [1, 0xff]]])
        await #expect(throws: StationJoin.Failure.joinRejected) {
            _ = try await StationJoin(
                model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: false
            ).run(
                identity: [0, 4, 0x41, 0x42], exchange: refused.exchange, send: { _ in },
                next: { 1 }, status: { _ in }, hotspotReady: { false },
                verifyOnNetwork: { false }, sleep: { _ in })
        }
        // A camera whose Wi-Fi limits are known says what to check; never on the phone's hotspot.
        let nano = CameraModel.resolve(modelId: 0x0019, name: nil)
        for hotspot in [false, true] {
            let refusing = StationScript([0x39: [[0, 1]], 0x47: [[1, 0xff], [1, 0xff], [1, 0xff]]])
            let expected =
                hotspot
                ? StationJoin.Failure.joinRejected
                : .refusedNetwork(
                    "Osmo Nano could not join this Wi-Fi. It needs 2.4 GHz, or 5 GHz on channels 149 to 165 with WPA2. It cannot join 6 GHz or WPA3-only networks. Check the router, the range and the password."
                )
            await #expect(throws: expected) {
                _ = try await StationJoin(
                    model: nano, ssid: "Rig Phone", password: "p", hotspot: hotspot
                ).run(
                    identity: [0, 4, 0x41, 0x42], exchange: refusing.exchange, send: { _ in },
                    next: { 1 }, status: { _ in }, hotspotReady: { true },
                    verifyOnNetwork: { false }, sleep: { _ in })
            }
        }
        await #expect(throws: StationJoin.Failure.rejected) {
            _ = try await StationJoin(
                model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: false
            ).run(
                identity: [0xe4], exchange: refused.exchange, send: { _ in }, next: { 1 },
                status: { _ in }, hotspotReady: { false }, verifyOnNetwork: { false },
                sleep: { _ in })
        }
    }

    /// Only bodies with a published specification or a test of their own have Wi-Fi limits.
    @Test func wifiLimitsAreRecordedOnlyWithEvidence() {
        let nano = CameraModel.resolve(modelId: 0x0019, name: nil)
        #expect(
            nano.stationWiFi
                == StationWiFiSupport(fiveGHzChannels: [149...165], sixGHz: false, wpa3: false))
        #expect(
            nano.stationWiFi?.note(camera: nano.name)
                == CameraNetworkNote(
                    title: "Osmo Nano needs 2.4 GHz with WPA2",
                    detail:
                        "5 GHz works on channels 149 to 165 only. It cannot join 6 GHz or WPA3-only networks."
                ))
        let action6 = CameraModel.resolve(modelId: 0x0018, name: nil)
        #expect(action6.stationWiFi?.wpa3 == nil && action6.stationWiFi?.sixGHz == false)
        #expect(
            action6.stationWiFi?.note(camera: action6.name)
                == CameraNetworkNote(
                    title: "Osmo Action 6 needs 2.4 GHz",
                    detail:
                        "5 GHz works on channels 36 to 48 and 149 to 165 only. It cannot join 6 GHz networks."
                ))
        for id in [0x0020, 0x0021, 0x0022, 0x0015, 0x0017] {
            #expect(CameraModel.resolve(modelId: id, name: nil).stationWiFi == nil)
        }
        #expect(CameraModel.resolve(modelId: 0x0019, name: nil, brand: .xtra).stationWiFi == nil)
    }

    @MainActor @Test func aFinalVerifyEndsTheJoinWhenItsReplyIsLost() async {
        struct AlreadyMember: Error {}
        let lost = StationScript([0x39: [[0, 1]]])
        var verifies = 0
        var thrown: Error?
        do {
            _ = try await StationJoin(
                model: pocket4(), ssid: "Rig Phone", password: "p", hotspot: false
            ).run(
                identity: [0, 4, 0x41, 0x42], exchange: lost.exchange, send: { _ in },
                next: { 1 }, status: { _ in }, hotspotReady: { false },
                verifyOnNetwork: {
                    verifies += 1
                    throw StationVerifyFinal(AlreadyMember())
                }, sleep: { _ in })
        } catch { thrown = error }
        #expect(thrown is StationVerifyFinal)
        #expect(verifies == 1, "the camera is not joined again")
        #expect(lost.sent.filter { $0 == 0x47 }.count == 1)
    }
}
