import Foundation
import Network
import OpenCineCore
import OpenCineCoreTestSupport
import Testing
@testable import Insta360Apple

@Suite(.timeLimit(.minutes(1))) @MainActor
struct LunaNetworkPermissionTests {
    @Test func explicitDenialIsNamedAtTheExistingDeadline() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        async let connected: Void = transport.connect(host: "192.0.2.1", port: 6666, localAddress: nil)
        try await native.time.waitForSleeps(1)
        native.states[0](.waiting(.dns(-65570)))
        #expect(native.durations == [.seconds(12)])
        native.time.advance(by: .seconds(12))
        do { try await connected; Issue.record("Denied connection cannot open") }
        catch let failure as ConnectionFailure {
            #expect(failure.reason == .permission(.localNetwork))
            #expect(failure.code == "com.opencapture.insta360.luna.local-network.denied")
            #expect(failure.actions == [.openSettings, .retry])
        }
    }

    /// Hardware cell 7a: the camera network was reachable well before the control link started
    /// (screen-address DHCP claim), so a denial counted 12 s from the link start reached the
    /// operator late. The denial is named 12 s after the network became reachable.
    @Test func denialIsNamedTwelveSecondsAfterTheNetworkBecameReachable() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        async let connected: Void = transport.connect(
            host: "192.0.2.1", port: 6666, localAddress: nil, reachableFor: .milliseconds(2400))
        // The link timeout and the shorter denial window may arm in either order.
        try await native.time.waitForSleeps(2)
        native.states[0](.waiting(.dns(-65570)))
        try #require(native.durations.sorted() == [.milliseconds(9600), .seconds(12)])
        native.time.advance(by: .milliseconds(9600))
        do { try await connected; Issue.record("Denied connection cannot open") }
        catch let failure as ConnectionFailure { #expect(failure.reason == .permission(.localNetwork)) }
    }

    @Test func denialSeenAfterTheReachabilityWindowIsNamedAtOnce() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        async let connected: Void = transport.connect(
            host: "192.0.2.1", port: 6666, localAddress: nil, reachableFor: .seconds(15))
        try await native.time.waitForSleeps(1)
        native.states[0](.waiting(.dns(-65570)))
        // Await the actual failure without ever advancing the outstanding link timeout.
        do { try await connected; Issue.record("Denied connection cannot open") }
        catch let failure as ConnectionFailure { #expect(failure.reason == .permission(.localNetwork)) }
    }

    @Test func ordinaryWaitingKeepsItsTwelveSecondsFromTheLinkStart() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        async let connected: Void = transport.connect(
            host: "192.0.2.1", port: 6666, localAddress: nil, reachableFor: .seconds(15))
        try await native.time.waitForSleeps(1)
        native.states[0](.waiting(.posix(.ENETDOWN)))
        #expect(native.durations == [.seconds(12)], "a slow non-denied link keeps its own deadline")
        native.time.advance(by: .seconds(12))
        do { try await connected; Issue.record("Unavailable connection cannot open") }
        catch let failure as ConnectionFailure { #expect(failure.reason == .linkLost) }
    }

    @Test func ordinaryWaitingKeepsItsGenericFailure() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        async let connected: Void = transport.connect(host: "192.0.2.1", port: 6666, localAddress: nil)
        try await native.time.waitForSleeps(1)
        native.states[0](.waiting(.posix(.ENETDOWN)))
        native.time.advance(by: .seconds(12))
        do { try await connected; Issue.record("Unavailable connection cannot open") }
        catch let failure as ConnectionFailure {
            #expect(failure.reason == .linkLost)
            #expect(failure.code == "com.opencapture.insta360.luna.video.failed")
        }
    }

    @Test func realReadyMayWinAfterAnEarlierDenial() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        async let connected: Void = transport.connect(host: "192.0.2.1", port: 6666, localAddress: nil)
        try await native.time.waitForSleeps(1)
        native.states[0](.waiting(.dns(-65570)))
        native.states[0](.ready)
        try await connected
    }

    @Test func cancellationSettlesEvenWhenNativeNeverCallsBack() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        let connecting = Task { try await transport.connect(host: "192.0.2.1", port: 6666, localAddress: nil) }
        try await native.time.waitForSleeps(1)
        connecting.cancel()
        do { try await connecting.value; Issue.record("Canceled opening cannot succeed") }
        catch { #expect(error is CancellationError) }
        native.states[0](.ready)
    }

    @Test func retiredDenialCannotPoisonTheSuccessor() async throws {
        let native = ControlledLunaOpening()
        let transport = LunaTCPTransport(opening: native.opening)
        defer { transport.disconnect() }
        let first = Task { try await transport.connect(host: "192.0.2.1", port: 6666, localAddress: nil) }
        try await native.time.waitForSleeps(1)
        first.cancel()
        _ = await first.result
        let second = Task { try await transport.connect(host: "192.0.2.2", port: 6666, localAddress: nil) }
        try await native.time.waitForSleeps(1)
        try #require(native.states.count == 2)
        native.states[0](.waiting(.dns(-65570)))
        native.states[1](.waiting(.posix(.ENETDOWN)))
        native.time.advance(by: .seconds(12))
        do { try await second.value; Issue.record("Unavailable connection cannot open") }
        catch let failure as ConnectionFailure { #expect(failure.reason == .linkLost) }
    }
}

/// SIMULATED: no NWConnection is started; state delivery and deadlines are controlled events.
@MainActor private final class ControlledLunaOpening {
    var states: [@MainActor (NWConnection.State) -> Void] = []
    var durations: [Duration] = []
    let time = ManualHostClock()
    var opening: LunaTCPTransport.Opening {
        .init(start: { [unowned self] _, state in states.append(state) },
            sleep: { [unowned self] duration in
                durations.append(duration)
                try await time.clock.sleep(duration)
            })
    }
}
