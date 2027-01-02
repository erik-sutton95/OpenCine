import Foundation
@testable import Insta360Apple
@testable import Insta360Protocol
import OpenCineCore
import OpenCineCoreTestSupport
import Testing

@MainActor @Suite(.timeLimit(.minutes(1)))
struct LunaConnectionAttemptTests {
    /// Script the wire at the socket boundary, including notifications queued before
    /// identity and a camera that withholds the stop-live reply during repair.
    private final class Camera: LunaControlLink {
        var onFrames: (([UCD2Frame]) -> Void)?
        var onDisconnect: ((String) -> Void)?
        var commandSource: LunaNativeCommandSource { .init(transport: self, epoch: 0, endpoint: self) }
        var serial = "LUNA-A"
        var greets = true
        var sent: [UInt16] = []
        var closed = false
        let stopped = FakeGate()

        func connect(host: String, port: UInt16, localAddress: String?, reachableFor: Duration) async throws {}

        func send(_ data: Data) async throws {
            if data == LunaProtocol.tcpPreface {
                if greets { onFrames?([try LunaProtocol.heartbeat(sequence: 1)]) }
                return
            }
            guard let request = try UCD2Frame(validating: data).plainMessage() else { return }
            sent.append(request.code)
            let body: Data
            switch request.code {
            case 8:
                let note = try UCD2Message(code: 8302, identifier: 0)
                onFrames?([try .plain(type: UCD2Frame.messageType, sequence: 2, payload: note.payload)])
                let options = try ProtoMessage.blob(field: 15, value: Data(serial.utf8))
                    + ProtoMessage.blob(field: 30, value: Data("1.2.7".utf8))
                    + ProtoMessage.blob(field: 48, value: Data(LunaModel.ultra.reportedName.utf8))
                body = try ProtoMessage.blob(field: 1, value: Data([48, 15, 30]))
                    + ProtoMessage.blob(field: 2, value: options)
            case 39:
                body = try ProtoMessage.integer(field: 1, value: LunaAuthorizationStatus.authorized.rawValue)
            case 2:
                stopped.open()
                return
            default:
                body = Data()
            }
            let reply = try UCD2Message(code: 200, identifier: request.identifier, body: body)
            onFrames?([try .plain(type: UCD2Frame.messageType, sequence: 3, payload: reply.payload)])
        }

        func send(
            _ data: Data, admission: LunaCommandAdmission, source: LunaNativeCommandSource,
            didDispatch: @escaping LunaCommandDidDispatch
        ) async throws {
            try admission.requireCurrent()
            didDispatch()
            try await send(data)
        }

        func sendBeforeClosing(_ data: Data) { closed = true }
        func disconnect() { closed = true }
    }

    private func dial(_ clock: ManualHostClock) -> LunaConnectionAttempt {
        LunaConnectionAttempt(
            cameraID: UUID(), route: .cameraWiFi(restoreAccessPoint: false),
            expectedSerial: "LUNA-A", clock: clock.clock)
    }

    private func open(_ attempt: LunaConnectionAttempt, _ camera: Camera) async throws {
        _ = try await attempt.openControl(
            host: "192.0.2.1", localAddress: nil, identity: UUID(), serial: camera.serial, link: camera)
    }

    @Test func aDifferentSerialCannotPublishOrReceiveControlBeforeFallback() async throws {
        let attempt = dial(ManualHostClock())
        defer { attempt.retire() }
        var notifications = 0
        attempt.onNotification = { _ in notifications += 1 }
        let wrong = Camera()
        wrong.serial = "LUNA-B"
        do {
            try await open(attempt, wrong)
            Issue.record("An address cannot override the saved identity")
        } catch let failure as ConnectionFailure {
            #expect(failure.reason == .wrongCamera)
        }
        #expect(wrong.closed)
        #expect(wrong.sent == [8])
        #expect(!attempt.authorized)
        let right = Camera()
        try await open(attempt, right)
        #expect(notifications == 0)
        #expect(attempt.authorized && !attempt.live)
        try await attempt.startLive()
        #expect(attempt.live)
    }

    @Test func replacementCancelsRepairAndIgnoresTheOldSocketsFinalCallbacks() async throws {
        let clock = ManualHostClock()
        let supervisor = LunaConnectionSupervisor()
        let old = dial(clock)
        supervisor.replace(with: old)
        let first = Camera()
        try await open(old, first)
        try await old.startLive()
        let lateDrop = first.onDisconnect
        let lateFrames = first.onFrames
        let repair = Task { try await old.restartLive() }
        await first.stopped.wait()

        let next = dial(clock)
        supervisor.replace(with: next)
        defer { supervisor.finish(next) }
        let second = Camera()
        try await open(next, second)
        try await next.startLive()
        let sentBeforeLateCallbacks = second.sent
        lateFrames?([try LunaProtocol.heartbeat(sequence: 4)])
        lateDrop?("old connection closed")
        supervisor.finish(old)
        await #expect(throws: CancellationError.self) { try await repair.value }
        #expect(first.closed)
        #expect(next.live && !second.closed)
        #expect(second.sent == sentBeforeLateCallbacks)
    }

    @Test func replacementReleasesGreetingAndStationWaitersWithoutAdvancingTime() async throws {
        let clock = ManualHostClock()
        let supervisor = LunaConnectionSupervisor()
        let old = dial(clock)
        supervisor.replace(with: old)
        let silent = Camera()
        silent.greets = false
        let opening = Task { try await old.perform { try await open(old, silent) } }
        try await clock.waitForSleeps(1)
        let next = dial(clock)
        supervisor.replace(with: next)
        await #expect(throws: CancellationError.self) { try await opening.value }
        #expect(silent.closed)
        let event = Task { await next.stationEvents.next(within: .seconds(45), on: clock.clock) }
        try await clock.waitForSleeps(1)
        supervisor.replace(with: nil)
        #expect(await event.value == nil)
        next.stationEvents.post(.wiFiStarted)
        #expect(await next.stationEvents.next(within: .seconds(45), on: clock.clock) == nil)
    }
}
