@testable import Insta360Apple
@testable import Insta360Protocol
import OpenCineCore
import OpenCineCoreTestSupport
import Testing

/// Firmware v1.2.7 leaves a Wi-Fi or hotspot setup's network about 60 s after each join; the
/// keep-alive asks it to join again over the control link. Waits run on a manual clock.
@MainActor @Suite struct LunaStationKeepAliveTests {
    private static let network = LunaStationNetwork(ssid: "Studio", password: "", hotspot: false)

    @MainActor private final class Link {
        let events = LunaStationEvents()
        var outcome: LunaStationJoinResult.Outcome? = .joined
        var sent: [LunaRequest] = []
        var failing = false
        var current = true
        var logs: [String] = []
        func send(_ request: LunaRequest) throws {
            sent.append(request)
            if failing { throw LunaProtocolError.invalidField(0) }
            if let outcome {
                events.post(.result(.init(outcome: outcome, ssid: "Studio", address: nil)))
            }
        }
    }

    private func keepAlive(_ link: Link, clock: ManualHostClock) -> LunaStationKeepAlive {
        LunaStationKeepAlive(
            send: { try link.send($0) }, clock: clock.clock, isCurrent: { link.current },
            log: { link.logs.append($0) }, events: link.events)
    }

    @Test func aPasswordCannotEnterAPlainRenewalFrame() throws {
        let request = try LunaProtocol.stationKeepAliveRequest(ssid: "Studio", password: "synthetic1")
        let join = try LunaProtocol.stationJoinRequest(ssid: "Studio", password: "synthetic1")
        #expect(request.wireCode == 112)
        #expect(request.requiresEncryption)
        #expect(request.body == join.body)
        #expect(throws: LunaProtocolError.responseEncryptionMismatch) {
            try request.plainFrame(identifier: 1, sequence: 1)
        }
        #expect(LunaProtocol.stationKeepAliveInterval < .seconds(60))
    }

    @Test func securedOrUnqualifiedConnectionsNeverSendAJoin() async {
        let link = Link()
        var renewal = keepAlive(link, clock: ManualHostClock())
        renewal.clock.sleep = { _ in throw CancellationError() }
        var warnings: [String] = []
        let protected = LunaStationNetwork(ssid: "Studio", password: "synthetic1", hotspot: true)
        for firmware: String? in [nil, "1.1.15", "1.2.70", "unknown"] {
            await renewal.run(Self.network, firmware: firmware) { warnings.append($0) }
        }
        #expect(warnings.isEmpty)
        await renewal.run(protected, firmware: "v1.2.7") { warnings.append($0) }
        #expect(link.sent.isEmpty)
        #expect(warnings.count == 1 && !warnings[0].contains(protected.password))
    }

    @Test(.timeLimit(.minutes(1)))
    func theJoinIsSentAtOnceThenEveryInterval() async throws {
        let link = Link()
        let clock = ManualHostClock()
        let run = Task { @MainActor in
            await keepAlive(link, clock: clock).run(Self.network, firmware: "1.2.7") {
                Issue.record("\($0)")
            }
        }
        try await clock.waitForSleeps(1)
        #expect(link.sent.count == 1)
        clock.advance(by: LunaProtocol.stationKeepAliveInterval)
        try await clock.waitForSleeps(1)
        #expect(link.sent.count == 2)
        clock.advance(by: LunaProtocol.stationKeepAliveInterval)
        try await clock.waitForSleeps(1)
        #expect(link.sent.count == 3)
        let open = try LunaProtocol.stationJoinRequest(ssid: Self.network.ssid, password: "")
        #expect(link.sent.allSatisfy { $0.wireCode == 112 && !$0.requiresEncryption && $0.body == open.body })
        run.cancel()
        await run.value
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissedAnswerIsLoggedAndTheNextJoinStillGoes() async throws {
        let link = Link()
        link.failing = true
        let clock = ManualHostClock()
        let run = Task { @MainActor in
            await keepAlive(link, clock: clock).run(Self.network, firmware: "1.2.7") {
                Issue.record("\($0)")
            }
        }
        try await clock.waitForSleeps(1)
        link.failing = false
        clock.advance(by: .seconds(5))
        try await clock.waitForSleeps(1)
        #expect(link.sent.count == 2)
        #expect(link.logs == [
            "luna: station keep-alive not confirmed (1 in a row)",
            "luna: station keep-alive answered again",
        ])
        #expect(!link.logs.contains { $0.contains("synthetic1") })
        run.cancel()
        await run.value
    }

    @Test(.timeLimit(.minutes(1)))
    func anAckAndAnUnrelatedNotificationDoNotExtendTheOriginalLease() async throws {
        let link = Link()
        let clock = ManualHostClock()
        var renewal = keepAlive(link, clock: clock)
        renewal.joinedAt = clock.now
        link.outcome = nil
        var recovering = false
        renewal.recover = { recovering = true }
        clock.advance(by: .seconds(42))
        let run = Task { @MainActor in
            await renewal.run(Self.network, firmware: "1.2.7") { Issue.record("\($0)") }
        }
        try await clock.waitForSleeps(1)
        link.events.post(.result(.init(outcome: .joined, ssid: nil, address: nil)))
        link.events.post(.result(.init(outcome: .joined, ssid: "Other", address: nil)))
        clock.advance(by: .seconds(10))
        await run.value
        #expect(recovering)
        #expect(link.sent.count == 1)
        #expect(!link.logs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNegativeResultIsRetriedBeforeExpiryAndOnlyJoinedConfirms() async throws {
        let link = Link()
        let clock = ManualHostClock()
        link.outcome = .networkNotFound
        let run = Task { @MainActor in
            await keepAlive(link, clock: clock).run(Self.network, firmware: "1.2.7") { Issue.record("\($0)") }
        }
        try await clock.waitForSleeps(1)
        #expect(link.logs.count == 1)
        link.outcome = .joined
        clock.advance(by: .seconds(5))
        try await clock.waitForSleeps(1)
        #expect(link.sent.count == 2)
        #expect(link.logs.last == "luna: station keep-alive answered again")
        run.cancel()
        await run.value
    }

    @Test(.timeLimit(.minutes(1)))
    func itStopsOnceTheConnectionIsGone() async throws {
        let link = Link()
        let clock = ManualHostClock()
        let run = Task { @MainActor in
            await keepAlive(link, clock: clock).run(Self.network, firmware: "1.2.7") {
                Issue.record("\($0)")
            }
        }
        try await clock.waitForSleeps(1)
        link.current = false
        clock.advance(by: LunaProtocol.stationKeepAliveInterval)
        await run.value
        #expect(link.sent.count == 1)
    }
}
