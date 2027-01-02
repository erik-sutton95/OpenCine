import CoreBluetooth
import Foundation
import OpenCineCoreTestSupport
import OpenCineCore
import Testing
@testable import Insta360Apple

/// Device cell 7d (DEF-INSTA-LUNA-OFF-RECOVERY): Luna fully off, then back on.
@Suite struct LunaBluetoothRecoveryTests {
    @MainActor @Test(.timeLimit(.minutes(1)), arguments: [8, 10])
    func aMissingAckRetiresTheLinkBeforeAnotherFrame(deadline: Int) async throws {
        let clock = ManualHostClock()
        let writer = LunaBluetoothWriter(clock: clock.clock)
        var chunks: [Data] = []
        var retired = false
        let first = Task {
            try await writer.write(Data([1, 2]), size: 1, submit: { chunks.append($0) }, abandon: { retired = true })
        }
        try await clock.waitForSleeps(1)
        let entered = FakeGate()
        let second = Task {
            entered.open()
            try await writer.write(Data([3]), size: 1, submit: { chunks.append($0) }, abandon: {})
        }
        await entered.wait()
        clock.advance(by: .seconds(deadline))
        if deadline == 8 {
            first.cancel()
            await #expect(throws: CancellationError.self) { try await first.value }
            await #expect(throws: CancellationError.self) { try await second.value }
            clock.advance(by: .seconds(2))
        } else {
            await #expect(throws: ConnectionFailure.self) { try await first.value }
            await #expect(throws: ConnectionFailure.self) { try await second.value }
        }
        writer.acknowledge(nil)
        #expect(retired)
        #expect(chunks == [Data([1])])
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func nativeWritesFinishEveryChunkBeforeTheNextFrame() async throws {
        let clock = ManualHostClock()
        let writer = LunaBluetoothWriter(clock: clock.clock)
        var chunks: [Data] = []
        let first = Task {
            try await writer.write(Data([1, 2]), size: 1, submit: { chunks.append($0) }, abandon: {})
        }
        try await clock.waitForSleeps(1)
        let entered = FakeGate()
        let second = Task {
            entered.open()
            try await writer.write(Data([3]), size: 1, submit: { chunks.append($0) }, abandon: {})
        }
        await entered.wait()
        #expect(chunks == [Data([1])])
        writer.acknowledge(nil)
        #expect(chunks == [Data([1]), Data([2])])
        writer.acknowledge(nil)
        try await first.value
        #expect(chunks == [Data([1]), Data([2]), Data([3])])
        writer.acknowledge(nil)
        try await second.value
    }

    /// A connect still pending for an absent camera is cancelled without any callback. Waiting
    /// for one left the camera marked "still closing" for the rest of the launch, so every
    /// later Try again failed until the app was relaunched.
    @Test func cancellingAPendingConnectAwaitsNoCallback() {
        #expect(!LunaBluetooth.awaitsCloseCallback(.connecting))
        #expect(!LunaBluetooth.awaitsCloseCallback(.disconnected))
        #expect(LunaBluetooth.awaitsCloseCallback(.connected))
        #expect(LunaBluetooth.awaitsCloseCallback(.disconnecting))
    }

    /// A camera that is off or out of range is named as missing, not as a Bluetooth conflict.
    @Test func timeoutForACameraNotAdvertisingSaysItIsMissing() {
        let missing = LunaBluetooth.connectTimeoutFailure(advertisedRecently: false)
        #expect(missing.reason == .notFound)
        #expect(missing.message.contains("turned on"))
        #expect(!missing.message.contains("other devices"))
        let held = LunaBluetooth.connectTimeoutFailure(advertisedRecently: true)
        #expect(held.reason == .timedOut)
        #expect(held.message.contains("other devices"))
    }
}
